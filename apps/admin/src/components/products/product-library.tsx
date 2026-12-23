'use client';

import { useRef, useState } from 'react';
import { useInfiniteQuery, useQueryClient } from '@tanstack/react-query';
import { Upload, Video, Music } from 'lucide-react';
import { toast } from 'sonner';
import { Button } from '@/components/ui/button';
import { Dialog } from '@/components/ui/dialog';
import { Input, Select } from '@/components/ui/field';
import { MediaImage } from '@/components/ui/media-image';
import { useDebounced } from '@/components/ui/pickers';
import { api } from '@/lib/api';
import type { MediaOut, Page } from '@/lib/types';
import { DriveImport } from './drive-import';
import { uploadFile } from '@/lib/upload';

type Asset = MediaOut & { originalName: string };
type Props = {
  onPick?: (items: MediaOut[]) => void;
  close?: () => void;
  exclude?: string[];
  replace?: 'visual' | 'audio';
};

const formats = {
  IMAGE: 'image/jpeg,image/png,image/webp,image/avif,image/heic,image/heif',
  VIDEO: 'video/mp4,video/quicktime,video/webm',
  AUDIO: 'audio/*',
};
const pending = (m: Asset) => m.status === 'UPLOADED' || m.status === 'PROCESSING';

export function ProductLibrary({ onPick, close, exclude = [], replace }: Props) {
  const [query, setQuery] = useState('');
  const q = useDebounced(query.trim());
  const [kind, setKind] = useState(replace === 'audio' ? 'AUDIO' : '');
  const [selected, setSelected] = useState<Asset[]>([]);
  const [preview, setPreview] = useState<Asset | null>(null);
  const [progress, setProgress] = useState('');
  const [errors, setErrors] = useState<string[]>([]);
  const file = useRef<HTMLInputElement>(null);
  const client = useQueryClient();
  const lib = useInfiniteQuery({
    queryKey: ['product-library', kind, q],
    refetchOnMount: 'always',
    initialPageParam: undefined as string | undefined,
    queryFn: ({ pageParam, signal }) =>
      api<Page<Asset>>('/admin/media', {
        query: {
          purpose: 'product',
          type: kind || undefined,
          q: q || undefined,
          cursor: pageParam,
          limit: 30,
        },
        signal,
      }),
    getNextPageParam: (page) => page.nextCursor ?? undefined,
    refetchInterval: (request) =>
      request.state.data?.pages.some((page) => page.items.some(pending)) ? 5000 : false,
  });
  // Unfinished direct uploads are private to the upload queue until completion.
  const items = (lib.data?.pages.flatMap((page) => page.items) ?? []).filter(
    (m) => m.status !== 'UPLOADING' && (replace !== 'visual' || m.type !== 'AUDIO'),
  );
  const upload = async (files: File[]) => {
    if (!files.length || progress) return;
    setErrors([]);
    setQuery('');
    setKind(replace === 'audio' ? 'AUDIO' : '');
    // Bound memory and network use, especially for multipart video uploads.
    let completed = 0;
    for (const [index, f] of files.entries()) {
      const report = (pct: number) =>
        setProgress(`${index + 1} of ${files.length} · ${f.name} · ${Math.round(pct)}%`);
      report(0);
      try {
        await uploadFile(f, 'product', report);
        completed++;
      } catch (err) {
        setErrors((prev) => [
          ...prev,
          f.name + ' — ' + (err instanceof Error ? err.message : 'Upload failed'),
        ]);
      }
    }
    await client.resetQueries({ queryKey: ['product-library'] });
    if (completed) toast.success(`${completed} uploaded. Select files once processing finishes.`);
    setProgress('');
  };
  const choose = (item: Asset) => {
    if (!onPick) return setPreview(item);
    setSelected((prev) =>
      prev.some((x) => x.id === item.id)
        ? prev.filter((x) => x.id !== item.id)
        : replace
          ? [item]
          : [...prev, item],
    );
  };
  const body = (
    <div className="grid min-w-0 gap-4">
      <div className="flex flex-wrap items-center gap-2">
        <div className="min-w-36 flex-1">
          <Input
            type="search"
            aria-label="Search media"
            placeholder="Search filename or alt text"
            value={query}
            onChange={(e) => setQuery(e.target.value)}
          />
        </div>
        {replace !== 'audio' && (
          <div>
            <Select aria-label="Media type" value={kind} onChange={(e) => setKind(e.target.value)}>
              <option value="">All media</option>
              <option value="IMAGE">Images</option>
              <option value="VIDEO">Videos</option>
              {!replace && <option value="AUDIO">Audio</option>}
            </Select>
          </div>
        )}
        <input
          ref={file}
          hidden
          type="file"
          multiple
          accept={replace === 'audio' ? formats.AUDIO : [formats.IMAGE, formats.VIDEO].join(',')}
          onChange={(e) => {
            void upload(Array.from(e.target.files ?? []));
            e.target.value = '';
          }}
        />
        {!onPick && <DriveImport />}
        <Button pending={!!progress} icon={<Upload />} onClick={() => file.current?.click()}>
          Upload files
        </Button>
      </div>
      {progress && (
        <p role="status" className="break-all text-sm">
          Uploading {progress}
        </p>
      )}
      {errors.length > 0 && (
        <div role="alert" className="text-sm text-danger">
          {errors.map((error, i) => (
            <p key={i}>{error}</p>
          ))}
        </div>
      )}
      {lib.isPending ? (
        <p role="status">Loading media…</p>
      ) : lib.isError ? (
        <Button variant="secondary" onClick={() => void lib.refetch()}>
          Couldn’t load media · Retry
        </Button>
      ) : (
        !items.length &&
        !lib.hasNextPage && <p className="py-12 text-center text-muted">No matching files</p>
      )}
      <div
        className={
          onPick
            ? 'grid grid-cols-2 gap-3 sm:grid-cols-4 md:grid-cols-5'
            : 'grid grid-cols-2 gap-4 sm:grid-cols-4 lg:grid-cols-6 xl:grid-cols-7'
        }
      >
        {items.map((m) => {
          const number = selected.findIndex((x) => x.id === m.id) + 1;
          const used = exclude.includes(m.id);
          const blocked =
            used || (m.status !== 'READY' && (onPick !== undefined || m.status !== 'FAILED'));
          return (
            <button
              key={m.id}
              type="button"
              title={m.originalName}
              disabled={blocked}
              aria-pressed={onPick ? !!number : undefined}
              className="min-w-0 rounded-sm text-left outline-offset-4 hover:opacity-85 disabled:opacity-60 aria-pressed:ring-2 aria-pressed:ring-ink aria-pressed:ring-offset-2"
              onClick={() => choose(m)}
            >
              <div className="relative flex aspect-[4/5] items-center justify-center overflow-hidden rounded-sm bg-hairline">
                {m.type === 'IMAGE' ? (
                  <MediaImage media={m} className="w-full" />
                ) : m.type === 'VIDEO' ? (
                  <>
                    {m.posterUrl && (
                      <img
                        loading="lazy"
                        className="absolute inset-0 size-full object-cover"
                        src={m.posterUrl}
                        alt=""
                      />
                    )}
                    <Video className="relative size-7 rounded-full bg-surface/90 p-1" />
                  </>
                ) : (
                  <Music />
                )}
                {!!number && (
                  <span className="absolute right-2 top-2 rounded-full bg-ink px-2 text-sm text-on-ink">
                    {number}
                  </span>
                )}
              </div>
              <span className="mt-1 block truncate text-xs">
                {m.originalName || m.alt || m.type}
              </span>
              <span className="text-xs text-muted">
                {used
                  ? 'Already added'
                  : pending(m)
                    ? 'Processing…'
                    : m.status === 'FAILED'
                      ? 'Failed · check file or sharing'
                      : m.durationMs
                        ? Math.ceil(m.durationMs / 1000) + ' s'
                        : m.width
                          ? m.width + ' × ' + m.height
                          : m.type}
              </span>
            </button>
          );
        })}
      </div>
      {lib.hasNextPage && (
        <Button
          variant="secondary"
          pending={lib.isFetchingNextPage}
          onClick={() => void lib.fetchNextPage()}
        >
          Load more
        </Button>
      )}
    </div>
  );
  if (onPick)
    return (
      <Dialog
        open
        size="lg"
        title={replace ? 'Replace media' : 'Media library'}
        description={
          replace
            ? 'Choose a ready file. Only this product will change.'
            : 'Select ready files in gallery order. Uploads appear here after processing.'
        }
        onOpenChange={(open) => {
          if (!open && !progress) close?.();
        }}
        footer={
          <>
            <Button variant="ghost" disabled={!!progress} onClick={close}>
              Cancel
            </Button>
            <Button
              disabled={!selected.length || !!progress}
              onClick={() => {
                if (selected.some((x) => exclude.includes(x.id)))
                  return toast.error('A selected file is already on this product.');
                onPick(selected);
                close?.();
              }}
            >
              {replace ? 'Replace' : 'Add selected (' + selected.length + ')'}
            </Button>
          </>
        }
      >
        {body}
      </Dialog>
    );
  return (
    <div className="grid gap-6">
      <header>
        <h1 className="font-display text-3xl">Media library</h1>
        <p className="mt-2 text-sm text-muted">
          Upload multiple photos or videos. Once processed, they’re available in Products → From
          library.
        </p>
      </header>
      {body}
      {preview && (
        <Dialog open title="Manage media" onOpenChange={() => setPreview(null)}>
          {preview.status === 'FAILED' ? (
            <p>
              Processing failed. Check the file format, size and Drive permissions before retrying.
            </p>
          ) : preview.type === 'IMAGE' ? (
            <img className="mx-auto max-h-[65vh]" src={preview.url} alt={preview.alt ?? ''} />
          ) : preview.type === 'VIDEO' ? (
            <video
              className="max-h-[65vh] w-full"
              controls
              playsInline
              poster={preview.posterUrl ?? undefined}
              src={preview.url}
            />
          ) : (
            <audio controls src={preview.url} />
          )}
          <ManageAsset
            asset={preview}
            done={() => {
              setPreview(null);
              void client.invalidateQueries({ queryKey: ['product-library'] });
            }}
          />
        </Dialog>
      )}
    </div>
  );
}

function ManageAsset({ asset, done }: { asset: Asset; done: () => void }) {
  const [name, setName] = useState(asset.originalName ?? '');
  const [alt, setAlt] = useState(asset.alt ?? '');
  const [confirm, setConfirm] = useState(false);
  const [busy, setBusy] = useState(false);
  const submit = async () => {
    setBusy(true);
    try {
      await api(
        '/media/' + asset.id,
        confirm
          ? { method: 'DELETE' }
          : { method: 'PATCH', body: { originalName: name.trim(), alt: alt.trim() } },
      );
      toast.success(confirm ? 'Media deleted' : 'Media updated');
      done();
    } catch (e) {
      toast.error(e instanceof Error ? e.message : 'Could not update media');
      setBusy(false);
    }
  };
  return (
    <div className="mt-4 grid gap-3 text-sm">
      {confirm ? (
        <p role="alert">
          Permanently delete “{asset.originalName}” from the library? Files in use cannot be
          deleted. Your original Drive file stays unchanged.
        </p>
      ) : (
        <>
          <label>
            Filename
            <Input maxLength={200} value={name} onChange={(e) => setName(e.target.value)} />
          </label>
          <label>
            Default alt text
            <Input maxLength={200} value={alt} onChange={(e) => setAlt(e.target.value)} />
          </label>
        </>
      )}
      <div className="flex flex-wrap justify-between gap-2">
        <Button variant="secondary" disabled={busy} onClick={() => setConfirm(!confirm)}>
          {confirm ? 'Cancel' : 'Delete…'}
        </Button>
        <Button
          pending={busy}
          variant={confirm ? 'danger' : 'primary'}
          disabled={!confirm && !name.trim()}
          onClick={submit}
        >
          {confirm ? 'Delete permanently' : 'Save changes'}
        </Button>
      </div>
    </div>
  );
}
