'use client';

import { useState } from 'react';
import { useInfiniteQuery, useQueryClient } from '@tanstack/react-query';
import { BellOff, FlaskConical, Inbox, Link2, Search, Trash2 } from 'lucide-react';
import { toast } from 'sonner';
import { ActionButton } from '@/components/ui/button';
import { Input } from '@/components/ui/field';
import { LinkButton, LoadMore, Rise, RowsSkeleton, Tabs, Toolbar } from '@/components/ui/kit';
import { useDebounced } from '@/components/ui/pickers';
import { Card, Chip, EmptyState, PageHeader, type Tone } from '@/components/ui/primitives';
import { api, ApiError } from '@/lib/api';
import { cn } from '@/lib/cn';
import { fmtAgo, fmtDateTime, fmtNum } from '@/lib/format';
import { PushPhonePreview } from './push-preview';

interface OutboxItem {
  id: string;
  createdAt: string;
  platform: string;
  provider: string;
  source: 'campaign' | 'product' | 'delivery' | 'chat' | 'system';
  title: string;
  body: string;
  image: string | null;
  deepLink: string | null;
  data: Record<string, unknown>;
  channel: string;
  priority: string;
  /** customer = Room Of Jeans, rider = Room Of Jeans Rider; null for admin devices. */
  app: 'customer' | 'rider' | null;
  recipient: { kind: 'customer' | 'admin'; id: string; name: string; phone: string | null } | null;
}
interface Page {
  items: OutboxItem[];
  nextCursor: string | null;
  sandbox: boolean;
  total: number;
}

const SOURCES = [
  { key: '', label: 'All' },
  { key: 'campaign', label: 'Campaigns' },
  { key: 'product', label: 'Product pushes' },
  { key: 'delivery', label: 'Delivery' },
  { key: 'chat', label: 'Chat' },
  { key: 'system', label: 'System' },
] as const;
type SourceKey = (typeof SOURCES)[number]['key'];
const SOURCE_TONE: Record<string, Tone> = { campaign: 'accent', product: 'accent', delivery: 'info', chat: 'neutral', system: 'neutral' };
const PLATFORM: Record<string, string> = { android: 'Android', ios: 'iPhone', web: 'Web', none: 'No device' };

/** Admin → Marketing → Push outbox: everything the push sandbox "sent", with a phone preview of each message. */
export function PushOutboxWorkspace() {
  const qc = useQueryClient();
  const [source, setSource] = useState<SourceKey>('');
  const [search, setSearch] = useState('');
  const q = useDebounced(search, 300);
  const [selected, setSelected] = useState<string | null>(null);
  const list = useInfiniteQuery({
    queryKey: ['push-outbox', source, q],
    queryFn: ({ pageParam }) => api<Page>('/admin/push/outbox', { query: { source: source || undefined, q: q.trim() || undefined, cursor: pageParam } }),
    initialPageParam: undefined as string | undefined,
    getNextPageParam: (p) => p.nextCursor ?? undefined,
    refetchInterval: 15_000,
  });
  const rows = list.data?.pages.flatMap((p) => p.items) ?? [];
  const first = list.data?.pages[0];
  const current = rows.find((r) => r.id === selected) ?? rows[0] ?? null;

  const clear = async () => {
    if (!window.confirm('Clear every sandbox message? Real notifications are not affected.')) return;
    try {
      const r = await api<{ deleted: number }>('/admin/push/outbox', { method: 'DELETE' });
      toast.success(`Cleared ${fmtNum(r.deleted)} message${r.deleted === 1 ? '' : 's'}`);
      await qc.invalidateQueries({ queryKey: ['push-outbox'] });
    } catch (e) {
      toast.error(e instanceof ApiError ? e.message : 'Could not clear the outbox');
    }
  };

  return (
    <>
      <PageHeader
        eyebrow="Marketing"
        title="Push outbox"
        description="Every notification the push sandbox would have sent — campaigns, product pushes and delivery updates — exactly as it lands on a phone. Nothing here left the server."
        actions={
          <>
            <LinkButton href="/settings/push" icon={<FlaskConical strokeWidth={1.5} />}>Push settings</LinkButton>
            {!!first?.total && <ActionButton variant="ghost" icon={<Trash2 strokeWidth={1.5} />} onAction={clear}>Clear</ActionButton>}
          </>
        }
      />
      {first && !first.sandbox && (
        <div className="mb-4 flex items-start gap-3 rounded-md border border-warning/40 bg-warning/8 px-4 py-3 text-[13px]" role="status">
          <BellOff className="mt-0.5 size-4 shrink-0 text-warning" strokeWidth={1.75} />
          <span>Push is <b>live</b> (not sandbox): new notifications go to real phones and do not appear here. Switch Settings → Push → Provider to <b>Sandbox</b> to test without sending.</span>
        </div>
      )}
      <div className="grid items-start gap-4 xl:grid-cols-[minmax(0,1fr)_340px]">
        <Card className="overflow-hidden">
          <Toolbar className="gap-3">
            <Tabs id="outbox-source" tabs={SOURCES.map((s) => ({ key: s.key, label: s.label }))} value={source} onChange={setSource} />
            <Input className="w-full sm:w-64" leading={<Search />} value={search} onChange={(e) => setSearch(e.target.value)} placeholder="Title, text or customer" aria-label="Search the outbox" />
          </Toolbar>
          {list.isPending ? (
            <RowsSkeleton rows={8} avatar />
          ) : rows.length === 0 ? (
            <EmptyState icon={<Inbox />} title="Nothing in the outbox" body={first?.sandbox ? 'Send a campaign, push a product or run `pnpm simulate:delivery` — each notification appears here.' : 'The outbox only fills while push is in sandbox mode.'} />
          ) : (
            <ol className="divide-y divide-hairline" aria-label="Sandbox notifications">
              {rows.map((r, i) => (
                <Rise as="li" key={r.id} i={i}>
                  <button
                    type="button"
                    onClick={() => setSelected(r.id)}
                    aria-current={current?.id === r.id}
                    className={cn('flex w-full items-start gap-4 px-5 py-3.5 text-left transition-colors hover:bg-ink/[0.025]', current?.id === r.id && 'bg-accent-soft/60 hover:bg-accent-soft/60')}
                  >
                    {r.image ? (
                      // eslint-disable-next-line @next/next/no-img-element
                      <img src={r.image} alt="" className="size-11 shrink-0 rounded-sm bg-canvas object-cover" />
                    ) : (
                      <span className="flex size-11 shrink-0 items-center justify-center rounded-sm bg-canvas text-muted"><Inbox className="size-4" strokeWidth={1.5} /></span>
                    )}
                    <span className="min-w-0 flex-1">
                      <span className="flex flex-wrap items-center gap-x-2 gap-y-1">
                        <span className="line-clamp-2 text-[14px] font-semibold">{r.title}</span>
                        <Chip tone={SOURCE_TONE[r.source] ?? 'neutral'}>{r.source}</Chip>
                        {r.app === 'rider' && <Chip tone="neutral">Rider app</Chip>}
                      </span>
                      <span className="mt-0.5 line-clamp-1 block text-[13px] text-muted">{r.body}</span>
                      <span className="mt-1 flex flex-wrap items-center gap-x-3 gap-y-0.5 text-xs text-subtle">
                        <span>{r.recipient ? `${r.recipient.name || r.recipient.phone || 'Customer'}${r.recipient.kind === 'admin' ? ' (admin)' : ''}` : 'Deleted account'}</span>
                        <span className={cn(r.platform === 'none' && 'text-warning')}>{PLATFORM[r.platform] ?? r.platform}</span>
                        {r.deepLink && <span className="inline-flex items-center gap-1 font-mono"><Link2 className="size-3" strokeWidth={1.75} />{r.deepLink}</span>}
                      </span>
                    </span>
                    <span className="shrink-0 text-xs text-subtle tabular" title={fmtDateTime(r.createdAt)}>{fmtAgo(r.createdAt)}</span>
                  </button>
                </Rise>
              ))}
            </ol>
          )}
          <LoadMore hasMore={list.hasNextPage} onMore={() => list.fetchNextPage()} />
        </Card>
        <Card className="p-5 xl:sticky xl:top-24">
          {current ? (
            <>
              <PushPhonePreview message={{ title: current.title, body: current.body, image: current.image, at: current.createdAt, platform: current.platform }} />
              <dl className="mt-5 grid grid-cols-[96px_1fr] gap-x-3 gap-y-2 text-[13px]">
                <dt className="text-muted">Opens</dt>
                <dd className="break-all font-mono text-[12px]">{current.deepLink ?? '—'}</dd>
                <dt className="text-muted">Channel</dt>
                <dd>{current.channel || 'default'} · {current.priority || 'high'} priority</dd>
                <dt className="text-muted">App</dt>
                <dd>{current.app === 'rider' ? 'Room Of Jeans Rider' : current.app === 'customer' ? 'Room Of Jeans (shopping)' : 'Admin'}</dd>
                <dt className="text-muted">Device</dt>
                <dd>{PLATFORM[current.platform] ?? current.platform}{current.provider ? ` · ${current.provider.toUpperCase()}` : ''}</dd>
                <dt className="text-muted">Data</dt>
                <dd className="min-w-0"><pre className="max-h-40 overflow-auto rounded-sm bg-canvas p-2 text-[11px] leading-4">{JSON.stringify(current.data, null, 2)}</pre></dd>
              </dl>
            </>
          ) : (
            <p className="py-10 text-center text-sm text-muted">Select a message to preview it on a phone.</p>
          )}
        </Card>
      </div>
    </>
  );
}
