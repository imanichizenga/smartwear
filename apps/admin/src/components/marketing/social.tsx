'use client';

import { useRef, useState } from 'react';
import { useSearchParams } from 'next/navigation';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { AnimatePresence, motion } from 'motion/react';
import { ArrowLeftRight, AtSign, Clock, ExternalLink, EyeOff, Layers, Play, RefreshCw, Search, Send, Upload, X } from 'lucide-react';
import { toast } from 'sonner';
import { AppLink } from '@/components/ui/app-link';
import { ActionButton, Button } from '@/components/ui/button';
import { Dialog } from '@/components/ui/dialog';
import { Field, Input, Select, Textarea } from '@/components/ui/field';
import { Rise, RowsSkeleton, Tabs } from '@/components/ui/kit';
import { MediaImage } from '@/components/ui/media-image';
import { MediaSlot, ProductPicker } from '@/components/ui/pickers';
import { Card, CardHeader, Chip, EmptyState, PageHeader, Switch } from '@/components/ui/primitives';
import { SourceBadge } from '@/components/ui/source-badge';
import { api, ApiError } from '@/lib/api';
import { cn } from '@/lib/cn';
import { fmtAgo, fmtDateTime } from '@/lib/format';
import type { MediaOut } from '@/lib/types';

type Kind = 'story' | 'post' | 'clip';
type Status = 'processing' | 'pending' | 'live' | 'hidden' | 'expired' | 'deleted' | 'failed';
interface Account { provider: 'instagram' | 'whatsapp' | 'facebook'; handle: string | null; name: string | null; avatar: MediaOut | null; id: string; lastSyncedAt: string | null; lastError: string | null; nextSyncAt: string | null }
interface Overview {
  instagram: { enabled: boolean; connected: boolean; username: string | null; loginMode: string; storiesSupported: boolean; tokenExpiresAt: string | null };
  whatsapp: { enabled: boolean; connected: boolean; displayPhone: string | null; staffNumbers: string[]; statusHours: number };
  facebook: { enabled: boolean; connected: boolean; pageName: string | null };
  accounts: Account[];
  counts: Record<Kind, number>;
  review: number;
  failed: number;
}
interface Item {
  id: string; provider: 'instagram' | 'whatsapp' | 'facebook'; kind: Kind; status: Status; caption: string | null; captionOverride: string | null; permalink: string | null;
  postedAt: string; expiresAt: string | null; thumb: MediaOut | null; slideCount: number; hasVideo: boolean; sender: string | null; error: string | null; reviewReason: string | null;
  products: { productId: string; title: string; source: 'code' | 'manual'; x: number | null; y: number | null }[];
}
interface Inbound { id: number; sender: string; type: string; outcome: string; detail: string | null; itemId: string | null; receivedAt: string }

const STATUS: Record<Status, { label: string; tone: 'success' | 'warning' | 'neutral' | 'danger' | 'accent' | 'info' }> = {
  live: { label: 'Live', tone: 'success' },
  pending: { label: 'Review', tone: 'accent' },
  processing: { label: 'Processing', tone: 'info' },
  hidden: { label: 'Hidden', tone: 'neutral' },
  expired: { label: 'Expired', tone: 'neutral' },
  deleted: { label: 'Deleted', tone: 'neutral' },
  failed: { label: 'Failed', tone: 'danger' },
};
const RATIO: Record<Kind, string> = { story: '9 / 16', post: '4 / 5', clip: '9 / 16' };

function countdown(iso: string | null) {
  if (!iso) return null;
  const ms = new Date(iso).getTime() - Date.now();
  if (ms <= 0) return 'expired';
  const h = Math.floor(ms / 3_600_000);
  const m = Math.floor((ms % 3_600_000) / 60_000);
  return h > 0 ? `${h}h ${m}m left` : `${m}m left`;
}

export function SocialWorkspace() {
  const params = useSearchParams();
  const [tab, setTab] = useState<Kind | 'whatsapp'>('post');
  const [status, setStatus] = useState<string>(params.get('status') ?? '');
  const [source, setSource] = useState('');
  const [q, setQ] = useState('');
  const overview = useQuery({ queryKey: ['social-overview'], queryFn: () => api<Overview>('/admin/social/overview'), refetchInterval: 60_000 });
  const o = overview.data;
  return (
    <>
      <PageHeader title="Social" description="What Instagram, Facebook and WhatsApp bring into the app: posts on Home, clips in Discover, stories and WhatsApp status in the Stories row." />
      <Accounts o={o} />
      <Card className="mt-4 overflow-hidden">
        <div className="flex flex-wrap items-center gap-3 border-b border-hairline px-3">
          <Tabs
            id="social"
            value={tab}
            onChange={setTab}
            counts={o ? { story: o.counts.story, post: o.counts.post, clip: o.counts.clip } : undefined}
            tabs={[{ key: 'story', label: 'Stories' }, { key: 'post', label: 'Posts' }, { key: 'clip', label: 'Clips' }, { key: 'whatsapp', label: 'WhatsApp' }]}
          />
        </div>
        {tab !== 'whatsapp' && (
          <div className="flex flex-wrap items-center gap-2 border-b border-hairline px-5 py-3">
            {[['', 'All'], ['pending', `Review${o?.review ? ` · ${o.review}` : ''}`], ['live', 'Live'], ['hidden', 'Hidden'], ['expired', 'Expired'], ['failed', 'Failed']].map(([k, label]) => (
              <button key={k} type="button" onClick={() => setStatus(k!)} className={cn('h-8 rounded-full border px-3 text-[12.5px] font-semibold transition-colors', status === k ? 'border-ink bg-ink text-on-ink' : 'border-hairline text-muted hover:border-ink/30 hover:text-ink')}>
                {label}
              </button>
            ))}
            <Select value={source} onChange={(e) => setSource(e.target.value)} aria-label="Source" className="ml-auto h-8 w-36 text-[13px]">
              <option value="">All sources</option>
              <option value="instagram">Instagram</option>
              <option value="facebook">Facebook</option>
              <option value="whatsapp">WhatsApp</option>
            </Select>
            <Input value={q} onChange={(e) => setQ(e.target.value)} placeholder="Search captions" aria-label="Search captions" className="h-8 w-48 text-[13px]" leading={<Search className="size-3.5" strokeWidth={1.5} />} />
          </div>
        )}
        <AnimatePresence mode="wait">
          <motion.div key={tab} initial={{ opacity: 0, y: 4 }} animate={{ opacity: 1, y: 0 }} exit={{ opacity: 0 }} transition={{ duration: 0.18 }}>
            {tab === 'whatsapp' ? <WhatsAppPanel o={o} /> : <Items kind={tab} status={status} source={source} q={q} storiesSupported={o?.instagram.storiesSupported ?? true} />}
          </motion.div>
        </AnimatePresence>
      </Card>
    </>
  );
}

/* ------------------------------------------------------------ accounts strip */
function Accounts({ o }: { o?: Overview }) {
  const qc = useQueryClient();
  const ig = o?.accounts.find((a) => a.provider === 'instagram');
  const fb = o?.accounts.find((a) => a.provider === 'facebook');
  type Counts = { new?: number; skipped?: string; posts?: { new: number }; clips?: { new: number } };
  const importNow = async (provider: 'instagram' | 'facebook') => {
    try {
      const r = await api<{ media?: Counts; stories?: Counts; facebook?: { media: Counts; stories: Counts } }>('/admin/social/import', { method: 'POST', body: { provider } });
      const part = provider === 'facebook' ? r.facebook : { media: r.media, stories: r.stories };
      const m = part?.media ?? {};
      const n = (m.new ?? 0) + (m.posts?.new ?? 0) + (m.clips?.new ?? 0) + (part?.stories?.new ?? 0);
      const label = provider === 'facebook' ? 'Facebook' : 'Instagram';
      toast.success(m.skipped ? m.skipped : n ? `${n} new from ${label}` : 'Up to date', { description: n ? 'Photos and videos are being processed — they appear in a minute.' : undefined });
      void qc.invalidateQueries({ queryKey: ['social-items'] });
      void qc.invalidateQueries({ queryKey: ['social-overview'] });
    } catch (e) {
      toast.error(e instanceof ApiError ? e.message : 'Import failed');
    }
  };
  if (!o) return <Card className="h-[92px] animate-pulse" />;
  return (
    <div className="grid gap-4 lg:grid-cols-2 2xl:grid-cols-3">
      <Card className="flex flex-wrap items-center gap-4 p-4">
        <div className="relative">
          {ig?.avatar ? <MediaImage media={ig.avatar} ratio="1 / 1" sizes="48px" className="size-12 rounded-full" /> : <div className="flex size-12 items-center justify-center rounded-full bg-ink/5"><AtSign className="size-5 text-muted" strokeWidth={1.5} /></div>}
          <SourceBadge source="instagram" className="absolute -bottom-0.5 -right-0.5" />
        </div>
        <div className="min-w-0 flex-1">
          <div className="truncate text-[15px] font-semibold">{o.instagram.connected ? `@${o.instagram.username ?? ig?.handle ?? 'instagram'}` : 'Instagram not connected'}</div>
          <div className="text-xs text-muted">
            {!o.instagram.connected ? (
              <AppLink href="/settings/social.instagram" className="underline">Connect in Settings</AppLink>
            ) : !o.instagram.enabled ? (
              'Import is off in Settings'
            ) : (
              <>Synced {fmtAgo(ig?.lastSyncedAt)}{ig?.nextSyncAt ? ` · next ${fmtAgo(ig.nextSyncAt)}` : ''}{!o.instagram.storiesSupported && ' · stories need Facebook Login'}</>
            )}
          </div>
          {ig?.lastError && <div className="mt-1 line-clamp-2 text-xs text-danger">{ig.lastError}</div>}
        </div>
        <ActionButton variant="secondary" size="sm" icon={<RefreshCw strokeWidth={1.5} />} disabled={!o.instagram.connected || !o.instagram.enabled} onAction={() => importNow('instagram')}>Import now</ActionButton>
      </Card>
      <Card className="flex flex-wrap items-center gap-4 p-4">
        <div className="relative">
          {fb?.avatar ? <MediaImage media={fb.avatar} ratio="1 / 1" sizes="48px" className="size-12 rounded-full" /> : <div className="flex size-12 items-center justify-center rounded-full bg-ink/5"><SourceBadge source="facebook" size={30} ring={false} /></div>}
          {fb?.avatar && <SourceBadge source="facebook" className="absolute -bottom-0.5 -right-0.5" />}
        </div>
        <div className="min-w-0 flex-1">
          <div className="truncate text-[15px] font-semibold">{o.facebook?.connected ? (o.facebook.pageName ?? fb?.name ?? 'Facebook Page') : 'Facebook not connected'}</div>
          <div className="text-xs text-muted">
            {!o.facebook?.connected ? (
              <AppLink href="/settings/social.facebook" className="underline">Connect in Settings</AppLink>
            ) : !o.facebook.enabled ? (
              'Import is off in Settings'
            ) : (
              <>Synced {fmtAgo(fb?.lastSyncedAt)}{fb?.nextSyncAt ? ` · next ${fmtAgo(fb.nextSyncAt)}` : ''}</>
            )}
          </div>
          {fb?.lastError && <div className="mt-1 line-clamp-2 text-xs text-danger">{fb.lastError}</div>}
        </div>
        <ActionButton variant="secondary" size="sm" icon={<RefreshCw strokeWidth={1.5} />} disabled={!o.facebook?.connected || !o.facebook.enabled} onAction={() => importNow('facebook')}>Import now</ActionButton>
      </Card>
      <Card className="flex flex-wrap items-center gap-4 p-4">
        <div className="flex size-12 items-center justify-center rounded-full bg-ink/5"><SourceBadge source="whatsapp" size={30} ring={false} /></div>
        <div className="min-w-0 flex-1">
          <div className="truncate text-[15px] font-semibold">{o.whatsapp.connected ? `WhatsApp ${o.whatsapp.displayPhone ?? ''}` : 'WhatsApp not connected'}</div>
          <div className="text-xs text-muted">
            {o.whatsapp.connected ? `${o.whatsapp.staffNumbers.length} staff can post · status lasts ${o.whatsapp.statusHours}h` : <AppLink href="/settings/social.whatsapp" className="underline">Set up in Settings</AppLink>}
          </div>
        </div>
        <NewStatusButton />
      </Card>
    </div>
  );
}

/* ------------------------------------------------------------ items grid */
function Items({ kind, status, source, q, storiesSupported }: { kind: Kind; status: string; source: string; q: string; storiesSupported: boolean }) {
  const [open, setOpen] = useState<Item | null>(null);
  const items = useQuery({
    queryKey: ['social-items', kind, status, source, q],
    queryFn: () => api<{ items: Item[] }>('/admin/social/items', { query: { kind, status: status || undefined, provider: source || undefined, q: q || undefined, limit: '60' } }),
    refetchInterval: (query) => (query.state.data?.items.some((i) => i.status === 'processing') ? 5000 : 60_000),
  });
  if (items.isPending) return <RowsSkeleton />;
  const rows = items.data?.items ?? [];
  if (rows.length === 0) {
    return (
      <EmptyState
        icon={kind === 'clip' ? <Play /> : kind === 'story' ? <Clock /> : <Layers />}
        title={status === 'pending' ? 'Nothing to review' : `No ${kind === 'story' ? 'stories' : kind + 's'} yet`}
        body={kind === 'story' ? (storiesSupported ? 'Instagram stories and WhatsApp statuses appear here while they are live.' : 'WhatsApp statuses appear here. Instagram stories need the Facebook Login connection mode.') : kind === 'clip' ? 'Reels and videos land here — they wait for review unless clips are set to publish automatically.' : 'Instagram feed posts (single photos and carousels) appear here after the next sync.'}
      />
    );
  }
  return (
    <>
      <div className={cn('grid gap-3 p-4', kind === 'post' ? 'grid-cols-2 sm:grid-cols-3 xl:grid-cols-5' : 'grid-cols-2 sm:grid-cols-4 xl:grid-cols-6')}>
        {rows.map((it, i) => (
          <Rise key={it.id} i={i}>
            <button type="button" onClick={() => setOpen(it)} className={cn('group relative block w-full overflow-hidden rounded-sm text-left', (it.status === 'hidden' || it.status === 'expired') && 'opacity-60')}>
              <div className="transition-transform duration-500 group-hover:scale-[1.03]">
                {it.thumb ? <MediaImage media={it.thumb} ratio={RATIO[kind]} sizes="220px" rounded="none" /> : <div className="bg-ink/5" style={{ aspectRatio: RATIO[kind] }} />}
              </div>
              <div className="absolute left-2 top-2 flex items-center gap-1.5">
                <SourceBadge source={it.provider} size={18} />
                {it.slideCount > 1 && <span className="flex h-5 items-center gap-1 rounded-full bg-black/45 px-1.5 text-[10.5px] font-semibold text-white backdrop-blur"><Layers className="size-3" strokeWidth={1.75} />{it.slideCount}</span>}
                {it.hasVideo && <Play className="size-4 text-white drop-shadow" strokeWidth={1.75} />}
              </div>
              <Chip tone={STATUS[it.status].tone} className="absolute right-2 top-2">{STATUS[it.status].label}</Chip>
              <div className="absolute inset-x-0 bottom-0 bg-gradient-to-t from-black/75 via-black/30 p-2.5 text-white">
                <div className="line-clamp-2 text-[12px] leading-4">{it.captionOverride ?? it.caption ?? <span className="opacity-70">No caption</span>}</div>
                <div className="mt-1.5 flex flex-wrap gap-x-2 text-[10.5px] opacity-85">
                  <span>{fmtAgo(it.postedAt)}</span>
                  {it.kind === 'story' && it.status === 'live' && <span>· {countdown(it.expiresAt)}</span>}
                  {it.products.length > 0 && <span>· {it.products.length} tagged</span>}
                  {it.sender && <span>· {it.sender}</span>}
                </div>
              </div>
            </button>
          </Rise>
        ))}
      </div>
      <ItemDialog key={open?.id ?? 'none'} item={open} onClose={() => setOpen(null)} />
    </>
  );
}

/* ------------------------------------------------------------ item dialog */
function ItemDialog({ item, onClose }: { item: Item | null; onClose: () => void }) {
  const qc = useQueryClient();
  // Mounted with key={item.id}: the draft starts from the item each time a different one opens.
  const [d, setDraft] = useState<{ captionOverride: string; products: Item['products'] } | null>(() => (item ? { captionOverride: item.captionOverride ?? '', products: item.products } : null));
  const [pending, setPending] = useState<{ x: number; y: number } | null>(null);
  const [drag, setDrag] = useState<string | null>(null);
  const box = useRef<HTMLDivElement>(null);
  const close = () => {
    setPending(null);
    onClose();
  };
  const refresh = () => {
    void qc.invalidateQueries({ queryKey: ['social-items'] });
    void qc.invalidateQueries({ queryKey: ['social-overview'] });
  };
  const patch = async (body: Record<string, unknown>, msg: string) => {
    if (!item) return;
    try {
      await api(`/admin/social/items/${item.id}`, { method: 'PATCH', body });
      toast.success(msg);
      refresh();
      close();
    } catch (e) {
      toast.error(e instanceof ApiError ? e.message : 'Could not save');
    }
  };
  const pos = (e: { clientX: number; clientY: number }) => {
    const r = box.current!.getBoundingClientRect();
    return { x: +Math.min(1, Math.max(0, (e.clientX - r.left) / r.width)).toFixed(3), y: +Math.min(1, Math.max(0, (e.clientY - r.top) / r.height)).toFixed(3) };
  };
  const products = d?.products ?? [];
  const setProducts = (p: Item['products']) => d && setDraft({ ...d, products: p });
  const save = () => patch({ captionOverride: d?.captionOverride ?? '', products: products.map(({ productId, x, y, source }) => ({ productId, x, y, source })) }, 'Saved');
  const canPublish = item && ['pending', 'hidden'].includes(item.status);
  return (
    <Dialog
      open={!!item}
      onOpenChange={(v) => !v && close()}
      size="lg"
      title={item ? `${{ instagram: 'Instagram', facebook: 'Facebook', whatsapp: 'WhatsApp' }[item.provider]} ${item.kind === 'story' ? (item.provider === 'whatsapp' ? 'status' : 'story') : item.kind}` : ''}
      footer={
        item && (
          <>
            {item.status === 'failed' && <ActionButton variant="secondary" className="mr-auto" icon={<RefreshCw strokeWidth={1.5} />} onAction={async () => { await api(`/admin/social/items/${item.id}/retry`, { method: 'POST' }); toast.success('Retrying'); refresh(); close(); }}>Retry</ActionButton>}
            {item.status === 'live' && <ActionButton variant="ghost" className="mr-auto" icon={<EyeOff strokeWidth={1.5} />} onAction={() => patch({ status: 'hidden' }, 'Hidden from the app')}>Hide</ActionButton>}
            <Button variant="ghost" onClick={close}>Cancel</Button>
            <ActionButton variant="secondary" onAction={save}>Save</ActionButton>
            {canPublish && <ActionButton icon={<Send strokeWidth={1.5} />} onAction={() => patch({ status: 'live', captionOverride: d?.captionOverride ?? '', products: products.map(({ productId, x, y, source }) => ({ productId, x, y, source })) }, 'Published')}>Publish</ActionButton>}
          </>
        )
      }
    >
      {item && d && (
        <div className="grid gap-5 md:grid-cols-[240px_1fr]">
          <div>
            <div
              ref={box}
              className={cn('relative select-none overflow-hidden rounded-sm', item.kind === 'clip' && 'cursor-crosshair')}
              onClick={(e) => { if (item.kind === 'clip' && !drag) setPending(pos(e)); }}
              onPointerMove={(e) => { if (drag) { const p = pos(e); setProducts(products.map((t) => (t.productId === drag ? { ...t, ...p } : t))); } }}
              onPointerUp={() => setTimeout(() => setDrag(null), 0)}
            >
              {item.thumb?.type === 'VIDEO' ? (
                <video src={item.thumb.sources?.mp4?.[0]?.url ?? item.thumb.url} poster={item.thumb.posterUrl ?? undefined} muted loop autoPlay playsInline className="w-full bg-ink object-cover" style={{ aspectRatio: RATIO[item.kind] }} />
              ) : item.thumb ? (
                <MediaImage media={item.thumb} ratio={RATIO[item.kind]} sizes="240px" rounded="none" />
              ) : (
                <div className="bg-ink/5" style={{ aspectRatio: RATIO[item.kind] }} />
              )}
              {item.kind === 'clip' &&
                products.map((t, i) => {
                  const x = t.x ?? (i % 2 === 0 ? 0.32 : 0.68);
                  const y = t.y ?? Math.min(0.25 + i * 0.12, 0.85);
                  return (
                    <span key={t.productId} onPointerDown={(e) => { e.stopPropagation(); setDrag(t.productId); }} onClick={(e) => e.stopPropagation()}
                      className="absolute flex -translate-x-1/2 -translate-y-1/2 cursor-grab items-center gap-1 rounded-full bg-white/95 py-0.5 pl-1 pr-2 text-[10px] font-semibold text-black shadow-floating active:cursor-grabbing" style={{ left: `${x * 100}%`, top: `${y * 100}%` }}>
                      <span className="size-2 rounded-full bg-black" />{t.title.slice(0, 18)}
                    </span>
                  );
                })}
              {pending && <span className="absolute size-4 -translate-x-1/2 -translate-y-1/2 animate-pulse rounded-full border-2 border-white bg-black/40" style={{ left: `${pending.x * 100}%`, top: `${pending.y * 100}%` }} />}
            </div>
            <div className="mt-2 flex flex-wrap items-center justify-between gap-2 text-xs text-muted">
              <span>{fmtDateTime(item.postedAt)}{item.slideCount > 1 ? ` · ${item.slideCount} slides` : ''}</span>
              {item.permalink && <a href={item.permalink} target="_blank" rel="noreferrer" className="inline-flex items-center gap-1 underline">Open on Instagram <ExternalLink className="size-3" strokeWidth={1.5} /></a>}
            </div>
            {item.kind === 'clip' && <p className="mt-1 text-xs text-muted">Tap the video to tag a product · drag to move</p>}
          </div>
          <div className="grid content-start gap-4">
            <div className="flex flex-wrap items-center gap-2">
              <Chip tone={STATUS[item.status].tone}>{STATUS[item.status].label}</Chip>
              {item.reviewReason === 'draft' && <Chip tone="neutral">#draft</Chip>}
              {item.kind === 'story' && item.expiresAt && <Chip tone="neutral">{countdown(item.expiresAt)}</Chip>}
              {item.sender && <span className="text-xs text-muted">from {item.sender}</span>}
            </div>
            {item.error && <p className="rounded-sm bg-danger-soft px-3 py-2 text-[13px] text-danger">{item.error}</p>}
            {item.kind !== 'story' && (
              <div className="flex items-center justify-between gap-3 rounded-sm border border-hairline px-3 py-2 text-[13px]">
                <span className="text-muted">{item.kind === 'clip' ? 'Shown in Discover' : 'Shown on Home → From our Instagram'}</span>
                <ActionButton size="sm" variant="ghost" icon={<ArrowLeftRight strokeWidth={1.5} />} onAction={() => patch({ kind: item.kind === 'clip' ? 'post' : 'clip' }, item.kind === 'clip' ? 'Moved to posts' : 'Moved to clips')}>
                  Move to {item.kind === 'clip' ? 'posts' : 'clips'}
                </ActionButton>
              </div>
            )}
            <AnimatePresence>
              {pending && (
                <motion.div initial={{ opacity: 0, y: -4 }} animate={{ opacity: 1, y: 0 }} exit={{ opacity: 0 }} className="rounded-sm border border-accent/50 bg-accent-soft/40 p-3">
                  <div className="mb-2 flex items-center justify-between text-[13px] font-semibold">Which product is here?<button type="button" aria-label="Cancel tag" onClick={() => setPending(null)}><X className="size-4" strokeWidth={1.5} /></button></div>
                  <ProductPicker value={[]} exclude={products.map((t) => t.productId)} onChange={(v) => { const p = v[0]; if (p) setProducts([...products, { productId: p.id, title: p.title, source: 'manual', ...pending }]); setPending(null); }} placeholder="Search the product in this spot" />
                </motion.div>
              )}
            </AnimatePresence>
            <Field label="Tagged products" help={item.kind === 'clip' ? undefined : 'Shoppers see a “Shop” pill. Product codes in the caption (#ROJ0142) tag automatically.'}>
              {() => (
                <div className="grid gap-2">
                  {products.length > 0 && (
                    <ul className="grid gap-1.5">
                      {products.map((t) => (
                        <li key={t.productId} className="flex items-center gap-2 rounded-sm border border-hairline px-3 py-1.5 text-[13px]">
                          <span className="flex-1 truncate">{t.title}</span>
                          {t.source === 'code' && <Chip tone="neutral">from caption</Chip>}
                          <button type="button" aria-label={`Remove ${t.title}`} onClick={() => setProducts(products.filter((x) => x.productId !== t.productId))}><X className="size-3.5" strokeWidth={1.5} /></button>
                        </li>
                      ))}
                    </ul>
                  )}
                  {item.kind !== 'clip' && <ProductPicker value={[]} exclude={products.map((t) => t.productId)} onChange={(v) => { const p = v[0]; if (p) setProducts([...products, { productId: p.id, title: p.title, source: 'manual', x: null, y: null }]); }} placeholder="Add a product" />}
                </div>
              )}
            </Field>
            <Field label="Caption in the app" optional help={item.caption ? 'The original stays on Instagram; this only changes what the app shows.' : undefined}>
              {(id) => <Textarea id={id} rows={4} value={d.captionOverride} onChange={(e) => setDraft({ ...d, captionOverride: e.target.value })} placeholder={item.caption ?? 'Add a caption'} />}
            </Field>
            {item.caption && <div className="rounded-sm bg-canvas px-3 py-2 text-xs text-muted"><div className="label-caps mb-1">Original</div><p className="whitespace-pre-line">{item.caption}</p></div>}
          </div>
        </div>
      )}
    </Dialog>
  );
}

/* ------------------------------------------------------------ WhatsApp */
function WhatsAppPanel({ o }: { o?: Overview }) {
  const log = useQuery({ queryKey: ['social-whatsapp'], queryFn: () => api<{ items: Inbound[] }>('/admin/social/whatsapp'), refetchInterval: 30_000 });
  return (
    <div className="grid gap-0 lg:grid-cols-[1fr_320px]">
      <div className="min-w-0 border-hairline lg:border-r">
        <CardHeader title="Last messages received" description="Photos and videos staff sent to the shop’s number, and what became of each." className="border-b" />
        {log.isPending ? (
          <RowsSkeleton />
        ) : (log.data?.items.length ?? 0) === 0 ? (
          <EmptyState icon={<Send />} title="Nothing received yet" body="Once the webhook is connected, messages appear here within seconds." />
        ) : (
          <ul className="divide-y divide-hairline">
            {log.data!.items.map((r) => (
              <li key={r.id} className="flex items-center gap-3 px-5 py-3 text-[13px]">
                <span className="w-28 shrink-0 font-mono text-xs text-muted">{r.sender}</span>
                <span className="w-14 shrink-0 text-muted">{r.type}</span>
                <span className="min-w-0 flex-1 truncate">{r.detail ?? '—'}</span>
                <Chip tone={r.outcome === 'live' ? 'success' : r.outcome === 'failed' || r.outcome === 'rejected' ? 'danger' : r.outcome === 'ignored' ? 'neutral' : 'info'}>{r.outcome}</Chip>
                <span className="w-20 shrink-0 text-right text-xs text-muted">{fmtAgo(r.receivedAt)}</span>
              </li>
            ))}
          </ul>
        )}
      </div>
      <div className="p-5">
        <div className="label-caps mb-2 text-muted">Staff allowed to post</div>
        {o?.whatsapp.staffNumbers.length ? (
          <ul className="mb-3 grid gap-1 font-mono text-[13px]">{o.whatsapp.staffNumbers.map((n) => <li key={n}>{n}</li>)}</ul>
        ) : (
          <p className="mb-3 text-[13px] text-muted">No one yet.</p>
        )}
        <AppLink href="/settings/social.whatsapp" className="text-[13px] font-semibold underline">Edit in Settings</AppLink>
        <div className="mt-5 rounded-sm bg-canvas p-3 text-xs leading-5 text-muted">
          Meta offers no API for WhatsApp Status. Staff send a photo or video to the shop’s number instead — add <b className="text-ink">#discover</b> for Discover, <b className="text-ink">#draft</b> to review first, or a product code like <b className="text-ink">#ROJ0142</b>.
        </div>
      </div>
    </div>
  );
}

function NewStatusButton() {
  const qc = useQueryClient();
  const [open, setOpen] = useState(false);
  const [media, setMedia] = useState<MediaOut | null>(null);
  const [caption, setCaption] = useState('');
  const [clip, setClip] = useState(false);
  const [draft, setDraft] = useState(false);
  const submit = async () => {
    try {
      await api('/admin/social/whatsapp/status', { body: { mediaId: media?.id, caption, kind: clip ? 'clip' : 'status', draft } });
      toast.success(clip ? 'Added to Discover' : draft ? 'Saved for review' : 'Added to Stories');
      setOpen(false);
      setMedia(null);
      setCaption('');
      void qc.invalidateQueries({ queryKey: ['social-items'] });
      void qc.invalidateQueries({ queryKey: ['social-overview'] });
    } catch (e) {
      toast.error(e instanceof ApiError ? e.message : 'Could not add');
    }
  };
  return (
    <>
      <Button size="sm" variant="secondary" icon={<Upload strokeWidth={1.5} />} onClick={() => setOpen(true)}>New WhatsApp status</Button>
      <Dialog open={open} onOpenChange={setOpen} title="New WhatsApp status" footer={<><Button variant="ghost" onClick={() => setOpen(false)}>Cancel</Button><ActionButton disabled={!media} onAction={submit}>{draft ? 'Save for review' : 'Publish'}</ActionButton></>}>
        <div className="grid gap-4 sm:grid-cols-[140px_1fr]">
          <MediaSlot media={media} onChange={setMedia} kinds={['IMAGE', 'VIDEO']} ratio="9 / 16" label="Photo or video" purpose="story" />
          <div className="grid content-start gap-4">
            <Field label="Caption" optional>{(id) => <Textarea id={id} rows={3} value={caption} onChange={(e) => setCaption(e.target.value)} placeholder="Fresh arrivals at the Msasani shop today" />}</Field>
            <label className="flex items-center gap-2 text-[13px]"><Switch checked={clip} onCheckedChange={setClip} label="Post to Discover" /> Post to Discover instead of Stories</label>
            <label className="flex items-center gap-2 text-[13px]"><Switch checked={draft} onCheckedChange={setDraft} label="Review first" /> Review first</label>
            <p className="text-xs text-muted">For when forwarding to the shop’s WhatsApp number isn’t convenient. It shows with the green WhatsApp ring.</p>
          </div>
        </div>
      </Dialog>
    </>
  );
}
