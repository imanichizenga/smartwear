'use client';

import { useState } from 'react';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { toast } from 'sonner';
import { Button } from '@/components/ui/button';
import { Dialog } from '@/components/ui/dialog';
import { api } from '@/lib/api';
import { uploadFile } from '@/lib/upload';

type DriveFile = { id: string; name: string; mimeType: string; sizeBytes?: number };
type Config = { clientId: string; key: string; imageLimit: number; videoLimit: number };
interface Builder {
  setAppId(id: string): Builder;
  setOAuthToken(token: string): Builder;
  setDeveloperKey(key: string): Builder;
  addView(view: unknown): Builder;
  enableFeature(feature: string): Builder;
  setCallback(cb: (r: { action: string; docs: DriveFile[] }) => void): Builder;
  build(): { setVisible(v: boolean): void };
}
type GoogleWindow = {
  gapi: {
    load(
      name: string,
      opts: { callback(): void; onerror(): void; timeout: number; ontimeout(): void },
    ): void;
  };
  google: {
    accounts: {
      oauth2: {
        initTokenClient(opts: {
          client_id: string;
          scope: string;
          callback(r: { access_token?: string }): void;
          error_callback(): void;
        }): { requestAccessToken(): void };
      };
    };
    picker: {
      DocsView: new () => { setMimeTypes(mimes: string): unknown };
      PickerBuilder: new () => Builder;
      Feature: { MULTISELECT_ENABLED: string };
    };
  };
};
const scripts = new Map<string, Promise<void>>();
function load(src: string) {
  if (!scripts.has(src))
    scripts.set(
      src,
      new Promise<void>((resolve, reject) => {
        const script = document.createElement('script');
        script.src = src;
        script.onload = () => resolve();
        script.onerror = () => {
          scripts.delete(src);
          reject(new Error('Google Drive could not load'));
        };
        document.head.appendChild(script);
      }),
    );
  return scripts.get(src);
}

export function DriveImport() {
  const [open, setOpen] = useState(false);
  const [links, setLinks] = useState('');
  const [busy, setBusy] = useState('');
  const client = useQueryClient();
  const config = useQuery({
    queryKey: ['drive-config'],
    queryFn: () => api<Config>('/admin/media/drive'),
  });
  const cfg = config.data;
  const ready = useQuery({
    queryKey: ['drive-picker'],
    enabled: open && !!cfg?.clientId && !!cfg.key,
    staleTime: Infinity,
    queryFn: async () => {
      await Promise.all([
        load('https://accounts.google.com/gsi/client'),
        load('https://apis.google.com/js/api.js'),
      ]);
      const sdk = window as unknown as GoogleWindow;
      await new Promise<void>((resolve, reject) =>
        sdk.gapi.load('picker', {
          callback: resolve,
          onerror: reject,
          timeout: 12000,
          ontimeout: reject,
        }),
      );
      return true;
    },
  });
  const finish = async () => {
    await client.resetQueries({ queryKey: ['product-library'] });
    setBusy('');
    setOpen(false);
  };
  const shared = async () => {
    setBusy('Importing…');
    try {
      const result = await api<{ count: number }>('/admin/media/drive', {
        body: { links: links.trim().split(/\s+/) },
      });
      toast.success(result.count + ' queued for import');
      setLinks('');
      await finish();
    } catch (e) {
      toast.error(e instanceof Error ? e.message : 'Import failed');
      setBusy('');
    }
  };
  const download = async (files: DriveFile[], token: string, options: Config) => {
    let count = 0;
    for (const [i, f] of files.entries()) {
      setBusy('Importing ' + (i + 1) + ' of ' + files.length);
      try {
        const limit = f.mimeType.startsWith('video/') ? options.videoLimit : options.imageLimit;
        if ((f.sizeBytes ?? 0) > limit) throw new Error('File too large');
        const res = await fetch(
          'https://www.googleapis.com/drive/v3/files/' +
            encodeURIComponent(f.id) +
            '?alt=media&supportsAllDrives=true',
          { headers: { Authorization: 'Bearer ' + token } },
        );
        if (!res.ok) throw new Error('Could not download from Drive');
        if (Number(res.headers.get('content-length')) > limit) throw new Error('File too large');
        await uploadFile(new File([await res.blob()], f.name, { type: f.mimeType }), 'product');
        count++;
      } catch (e) {
        toast.error(f.name + ' — ' + (e instanceof Error ? e.message : 'Import failed'));
      }
    }
    if (count) toast.success(count + ' imported for processing');
    await finish();
  };
  const browse = () => {
    if (!cfg || !ready.data) return;
    const { google } = window as unknown as GoogleWindow;
    const fail = () => {
      setBusy('');
      toast.error('Google Drive access was not granted. Check account and Google settings.');
    };
    setBusy('Connecting…');
    google.accounts.oauth2
      .initTokenClient({
        client_id: cfg.clientId,
        scope: 'https://www.googleapis.com/auth/drive.file',
        error_callback: fail,
        callback: ({ access_token: token }) => {
          if (!token) return fail();
          setOpen(false);
          setBusy('');
          const picker = google.picker;
          const view = new picker.DocsView().setMimeTypes(
            'image/jpeg,image/png,image/webp,image/avif,image/heic,image/heif,video/mp4,video/webm,video/quicktime',
          );
          new picker.PickerBuilder()
            .setAppId(cfg.clientId.split('-')[0]!)
            .setOAuthToken(token)
            .setDeveloperKey(cfg.key)
            .addView(view)
            .enableFeature(picker.Feature.MULTISELECT_ENABLED)
            .setCallback((r) => {
              if (r.action === 'picked') void download(r.docs, token, cfg);
            })
            .build()
            .setVisible(true);
        },
      })
      .requestAccessToken();
  };
  return (
    <>
      <Button variant="secondary" disabled={!!busy} onClick={() => setOpen(true)}>
        {busy || 'Google Drive'}
      </Button>
      <Dialog
        open={open}
        onOpenChange={(v) => {
          if (!busy) setOpen(v);
        }}
        title="Import from Google Drive"
      >
        <div className="grid gap-4 text-sm">
          {cfg?.clientId && cfg.key ? (
            <Button disabled={!ready.data || !!busy} onClick={browse}>
              {ready.isError ? 'Google Picker unavailable' : 'Choose files from my Drive'}
            </Button>
          ) : (
            <p>
              For private files, configure the Google web client ID and Picker key in authentication
              settings, or choose files from a synced Drive folder via Upload files.
            </p>
          )}
          <label>
            Shared file links · one per line
            <textarea
              rows={4}
              className="mt-2 block w-full rounded-md border border-hairline bg-surface p-3"
              placeholder="https://drive.google.com/file/d/…/view"
              value={links}
              onChange={(e) => setLinks(e.target.value)}
            />
          </label>
          <p className="text-muted">
            Use up to 20 downloadable image or video links accessible without signing in. Folders
            aren’t supported. Imported copies are independent of Drive.
          </p>
          <Button pending={!!busy} disabled={!links.trim()} onClick={shared}>
            Import links
          </Button>
        </div>
      </Dialog>
    </>
  );
}
