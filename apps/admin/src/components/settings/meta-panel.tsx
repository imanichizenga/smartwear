'use client';

import { useEffect, useState } from 'react';
import { useRouter, useSearchParams } from 'next/navigation';
import { useQuery } from '@tanstack/react-query';
import { Check, Copy, KeyRound, Link2 } from 'lucide-react';
import { toast } from 'sonner';
import { ActionButton, Button } from '@/components/ui/button';
import { Card, CardHeader, Chip } from '@/components/ui/primitives';
import { SourceBadge } from '@/components/ui/source-badge';
import { api, ApiError } from '@/lib/api';
import { fmtAgo } from '@/lib/format';

type Value = Record<string, unknown>;
interface MetaUrls {
  whatsapp: string;
  instagram: string;
  oauthRedirect: string;
}

/**
 * Settings → Meta App / Instagram / WhatsApp: the values to paste into the Meta console (callback URLs, OAuth
 * redirect URI) with copy buttons, plus Connect Instagram and Regenerate verify token — without leaving the page.
 */
export function MetaPanel({ group, value, dirty }: { group: string; value: Value; dirty: boolean }) {
  const router = useRouter();
  const params = useSearchParams();
  const urls = useQuery({ queryKey: ['social-meta-urls'], queryFn: () => api<MetaUrls>('/admin/social/meta') });
  const [now] = useState(() => Date.now());

  // Back from Meta's consent screen (?connect=ok|error).
  useEffect(() => {
    const c = params.get('connect');
    if (!c) return;
    if (c === 'ok') toast.success('Instagram connected', { description: 'Press Test connection to check permissions.' });
    else toast.error('Instagram was not connected', { description: { expired: 'The sign-in took too long — try again.', denied: 'Permission was declined on Instagram.', exchange: 'Meta rejected the code — check the App ID, secret and redirect URI.' }[params.get('reason') ?? ''] ?? 'Try again.' });
    router.replace(`/settings/${group}`);
  }, [params, group, router]);

  const connect = async () => {
    try {
      const r = await api<{ url: string }>('/admin/social/instagram/connect', { method: 'POST' });
      window.location.assign(r.url);
    } catch (e) {
      toast.error(e instanceof ApiError ? e.message : 'Could not start the connection');
    }
  };
  const regenerate = async () => {
    try {
      await api('/admin/social/meta/verify-token', { method: 'POST' });
      toast.success('New verify token saved', { description: 'Paste it into the Meta console webhook settings.' });
      router.refresh();
      window.location.reload();
    } catch (e) {
      toast.error(e instanceof ApiError ? e.message : 'Could not regenerate');
    }
  };

  const u = urls.data;
  if (group === 'meta') {
    return (
      <Card className="mb-4">
        <CardHeader
          title="Webhooks"
          description="Paste these into the Meta console: Instagram → Webhooks, and WhatsApp → Configuration → Webhook. Use the verify token below for both."
          actions={<ActionButton variant="secondary" icon={<KeyRound strokeWidth={1.5} />} onAction={regenerate}>Regenerate verify token</ActionButton>}
        />
        <CopyRow label="WhatsApp callback URL" text={u?.whatsapp} />
        <CopyRow label="Instagram callback URL" text={u?.instagram} help="Optional — lets stories leave the app the moment they end on Instagram (story_insights)." />
      </Card>
    );
  }
  if (group === 'social.instagram') {
    const connected = Boolean(value.username || value.igUserId);
    const expires = typeof value.tokenExpiresAt === 'string' ? value.tokenExpiresAt : null;
    const daysLeft = expires ? Math.floor((new Date(expires).getTime() - now) / 86_400_000) : null;
    return (
      <Card className="mb-4">
        <CardHeader
          title={
            <span className="flex items-center gap-2">
              <SourceBadge source="instagram" size={18} ring={false} /> {connected ? `@${String(value.username || value.igUserId)}` : 'Not connected'}
              {daysLeft !== null && <Chip tone={daysLeft > 15 ? 'success' : daysLeft > 0 ? 'warning' : 'danger'}>{daysLeft > 0 ? `Token: ${daysLeft} days left` : 'Token expired'}</Chip>}
            </span>
          }
          description={connected ? `Connected with ${value.loginMode === 'facebook_login' ? 'Facebook Login' : 'Instagram Login'}${expires ? ` · refreshed automatically, expires ${fmtAgo(expires)}` : ''}.` : 'Connect once — the server keeps the token fresh.'}
          actions={<ActionButton icon={<Link2 strokeWidth={1.5} />} disabled={dirty} onAction={connect}>{connected ? 'Reconnect' : 'Connect Instagram'}</ActionButton>}
        />
        {dirty && <p className="border-b border-hairline px-5 py-3 text-xs text-muted">Save first — Connect uses the saved connection mode.</p>}
        <CopyRow label="OAuth redirect URI" text={u?.oauthRedirect} help="Add it under Instagram → Business login settings (or Facebook Login → Valid OAuth redirect URIs)." />
        {value.loginMode !== 'facebook_login' && (
          <p className="px-5 py-3 text-xs text-muted">Instagram Login imports posts and reels. Meta serves Stories (and captions on some accounts) only through Facebook Login — switch the mode if you need them.</p>
        )}
      </Card>
    );
  }
  if (group === 'social.whatsapp') {
    return (
      <Card className="mb-4">
        <CardHeader title={<span className="flex items-center gap-2"><SourceBadge source="whatsapp" size={18} ring={false} /> How WhatsApp status works here</span>} />
        <p className="border-b border-hairline px-5 py-3 text-[13px] leading-5 text-muted">
          Meta does not offer any API to read or publish WhatsApp Status — neither yours nor your contacts’. So staff <b className="text-ink">send the photo or video to the shop’s WhatsApp Business number</b>: it appears in the app’s Stories row with a green ring and expires after the hours you set. You can also upload one in Admin → Marketing → Social.
        </p>
        <CopyRow label="WhatsApp callback URL" text={u?.whatsapp} help="WhatsApp → Configuration → Webhook, with the verify token from Meta App settings. Subscribe the “messages” field." />
      </Card>
    );
  }
  return null;
}

function CopyRow({ label, text, help }: { label: string; text?: string; help?: string }) {
  const [copied, setCopied] = useState(false);
  const copy = async () => {
    if (!text) return;
    await navigator.clipboard.writeText(text);
    setCopied(true);
    setTimeout(() => setCopied(false), 1600);
  };
  return (
    <div className="border-b border-hairline px-5 py-4 last:border-b-0">
      <div className="label-caps mb-2 text-muted">{label}</div>
      <div className="flex items-center gap-2">
        <code className="min-w-0 flex-1 truncate rounded-sm border border-hairline bg-canvas px-3 py-2 font-mono text-[12.5px]">{text ?? '…'}</code>
        <Button variant="secondary" size="icon" onClick={() => void copy()} aria-label={`Copy ${label}`} disabled={!text}>
          {copied ? <Check className="size-4 text-success" strokeWidth={2} /> : <Copy className="size-4" strokeWidth={1.5} />}
        </Button>
      </div>
      {help && <p className="mt-2 text-xs text-muted">{help}</p>}
      {text && !text.startsWith('https://') && <p className="mt-2 text-xs text-warning">Meta only calls HTTPS addresses — set PUBLIC_API_URL to your public API domain in production.</p>}
    </div>
  );
}
