'use client';

import { useMemo, useState } from 'react';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { BellRing, Clock, Moon, Send, Smartphone } from 'lucide-react';
import { toast } from 'sonner';
import { PushPhonePreview } from '@/components/marketing/push-preview';
import { ActionButton, Button } from '@/components/ui/button';
import { Dialog } from '@/components/ui/dialog';
import { Field, Input, Select, Textarea } from '@/components/ui/field';
import { fromLocalInput, toLocalInput } from '@/components/ui/kit';
import { useDebounced } from '@/components/ui/pickers';
import { Chip, Skeleton } from '@/components/ui/primitives';
import { api, ApiError } from '@/lib/api';
import { useStores } from '@/lib/catalog';
import { cn } from '@/lib/cn';
import { fmtDateTime, fmtNum } from '@/lib/format';
import type { MediaOut } from '@/lib/types';

/**
 * Milestone 8 — "Push to customers" from the product editor. A compact composer: title (the product name), body
 * (tagline + price), the cover as the rich picture, audience (all · segment · wholesale · department · has ordered ·
 * near a store), now or later, "Send test to me", and a phone preview in light and dark. It creates a push Campaign
 * for this product (`POST /admin/products/<id>/push`), so Campaigns, the Push outbox and the report all see it.
 */

type Segment = 'all' | 'wholesale' | 'ordered' | 'custom';
interface Audience {
  customerTypes?: string[];
  departments?: string[];
  hasOrdered?: boolean;
  storeIds?: string[];
}
interface PushStats {
  audience?: number;
  recipients?: number;
  delivered?: number;
  opened?: number;
  openRate?: number;
  capped?: number;
  quietHoursDeferred?: boolean;
}
interface PushRow {
  id: string;
  title: string | null;
  body: string;
  status: string;
  scheduledAt: string | null;
  sentAt: string | null;
  createdAt: string;
  stats: PushStats;
}
interface Summary {
  product: { id: string; title: string; slug: string; status: string };
  defaults: { title: string; body: string; bodySw: string | null };
  image: MediaOut | null;
  route: string;
  sandbox: boolean;
  rules: { quietHours: [string, string] | null; quietUntil: string | null; maxPerDay: number; maxPerWeek: number };
  pushes: PushRow[];
}

const people = (n: number) => `${fmtNum(n)} ${n === 1 ? 'person' : 'people'}`;

const chip = (on: boolean) => cn('h-8 rounded-sm border px-2.5 text-[13px] transition-colors', on ? 'border-ink bg-ink text-on-ink' : 'border-hairline hover:border-ink/40');

const jpeg = (m: MediaOut | null) => m?.sources?.jpeg?.find((s) => s.width >= 640)?.url ?? m?.sources?.jpeg?.at(-1)?.url ?? m?.url ?? null;

export function PushToCustomersButton({ productId, published }: { productId: string; published: boolean }) {
  const [open, setOpen] = useState(false);
  return (
    <>
      <Button
        variant="secondary"
        icon={<BellRing strokeWidth={1.5} />}
        disabled={!published}
        title={published ? undefined : 'Publish the product first — the notification opens its page'}
        onClick={() => setOpen(true)}
        data-testid="push-to-customers"
      >
        Push to customers
      </Button>
      {open && <ProductPushDialog productId={productId} open={open} onOpenChange={setOpen} />}
    </>
  );
}

function ProductPushDialog({ productId, open, onOpenChange }: { productId: string; open: boolean; onOpenChange: (v: boolean) => void }) {
  const qc = useQueryClient();
  const q = useQuery({ queryKey: ['product-push', productId], queryFn: () => api<Summary>(`/admin/products/${productId}/push`) });
  const stores = useStores();
  const [title, setTitle] = useState<string | null>(null);
  const [body, setBody] = useState<string | null>(null);
  const [segment, setSegment] = useState<Segment>('all');
  const [aud, setAud] = useState<Audience>({});
  const [later, setLater] = useState(false);
  const [at, setAt] = useState<string | null>(null);
  const d = q.data;
  const t = title ?? d?.defaults.title ?? '';
  const b = body ?? d?.defaults.body ?? '';

  const audience = useMemo<Audience & { segment?: string }>(() => {
    if (segment === 'custom') return aud;
    return { segment, ...(aud.storeIds?.length ? { storeIds: aud.storeIds } : {}) };
  }, [segment, aud]);
  const resolved = useMemo<Audience>(() => (segment === 'wholesale' ? { customerTypes: ['WHOLESALE'], storeIds: aud.storeIds } : segment === 'ordered' ? { hasOrdered: true, storeIds: aud.storeIds } : segment === 'all' ? { storeIds: aud.storeIds } : aud), [segment, aud]);
  const debounced = useDebounced(resolved, 300);
  const reach = useQuery({ queryKey: ['push-reach', debounced], queryFn: () => api<{ audience: number }>('/admin/campaigns/estimate', { body: { channel: 'push', audience: debounced } }), placeholderData: (p) => p });

  const send = async () => {
    try {
      const c = await api<PushRow>(`/admin/products/${productId}/push`, { body: { title: t, body: b, audience, scheduledAt: later ? at : null } });
      toast.success(c.status === 'SCHEDULED' ? `Scheduled for ${fmtDateTime(c.scheduledAt!)}` : `Sending to ${people(c.stats.audience ?? 0)}`);
      await qc.invalidateQueries({ queryKey: ['product-push', productId] });
      onOpenChange(false);
    } catch (e) {
      toast.error(e instanceof ApiError ? e.message : 'Couldn’t send the push');
    }
  };
  const test = async () => {
    try {
      const r = await api<{ devices: number; delivered: number; sandbox: boolean }>(`/admin/products/${productId}/push`, { body: { test: true, title: t, body: b } });
      toast.success(r.sandbox ? 'Test written to the Push outbox (sandbox)' : `Test sent to ${r.delivered} of your ${r.devices} device${r.devices === 1 ? '' : 's'}`);
    } catch (e) {
      toast.error(e instanceof ApiError ? e.message : 'Couldn’t send the test');
    }
  };

  const quietNow = d?.rules.quietUntil && !later;
  return (
    <Dialog
      open={open}
      onOpenChange={onOpenChange}
      size="lg"
      title="Push to customers"
      description={d ? `A notification that opens ${d.product.title} in the app and on the web.` : undefined}
      footer={
        <div className="flex w-full flex-wrap items-center gap-2">
          <ActionButton variant="ghost" icon={<Smartphone strokeWidth={1.5} />} disabled={!d || !b.trim()} onAction={test} data-testid="push-test">Send test to me</ActionButton>
          <span className="ml-auto text-[13px] text-muted tabular" data-testid="push-reach">{reach.data ? `Reaches ${people(reach.data.audience)}` : ' '}</span>
          <ActionButton icon={later ? <Clock strokeWidth={1.5} /> : <Send strokeWidth={1.5} />} disabled={!d || !b.trim() || (later && !at)} onAction={send} data-testid="push-send">
            {later ? 'Schedule' : 'Send now'}
          </ActionButton>
        </div>
      }
    >
      {q.isError ? (
        <div className="px-6 py-16 text-center" role="alert">
          <p className="font-display text-xl">We couldn’t load this product’s pushes</p>
          <p className="mt-1 text-sm text-muted">{q.error instanceof ApiError ? q.error.message : 'Check your connection and try again.'}</p>
          <Button className="mt-4" variant="secondary" onClick={() => void q.refetch()}>Try again</Button>
        </div>
      ) : !d ? (
        <div className="grid gap-6 p-6 md:grid-cols-[1fr_264px]">
          <div className="grid gap-4">{[0, 1, 2, 3].map((i) => <Skeleton key={i} className="h-10" />)}</div>
          <Skeleton className="h-[480px] rounded-[34px]" />
        </div>
      ) : (
        <div className="grid gap-6 p-6 md:grid-cols-[1fr_264px]">
          <div className="grid content-start gap-4">
            {d.sandbox && <p className="rounded-sm bg-accent-soft/60 px-3 py-2 text-[13px]"><span className="font-semibold">Sandbox:</span> nothing leaves the server — every notification goes to Marketing → Push outbox.</p>}
            <Field label="Title">{(id) => <Input id={id} value={t} maxLength={80} onChange={(e) => setTitle(e.target.value)} />}</Field>
            <Field label="Message" help="Starts as the tagline and the price.">{(id) => <Textarea id={id} rows={3} value={b} maxLength={480} onChange={(e) => setBody(e.target.value)} />}</Field>
            <div>
              <div className="label-caps mb-2 text-muted">Audience</div>
              <div className="flex flex-wrap gap-1.5" role="group" aria-label="Audience">
                {([['all', 'Everyone'], ['ordered', 'Has ordered'], ['wholesale', 'Wholesale'], ['custom', 'Segment…']] as const).map(([k, label]) => (
                  <button key={k} type="button" aria-pressed={segment === k} className={chip(segment === k)} onClick={() => setSegment(k)}>{label}</button>
                ))}
              </div>
              {segment === 'custom' && (
                <div className="mt-3 flex flex-wrap gap-1.5">
                  {(['RETAIL', 'WHOLESALE'] as const).map((ct) => {
                    const on = !!aud.customerTypes?.includes(ct);
                    return <button key={ct} type="button" className={chip(on)} onClick={() => setAud({ ...aud, customerTypes: on ? aud.customerTypes!.filter((x) => x !== ct) : [...(aud.customerTypes ?? []), ct] })}>{ct === 'RETAIL' ? 'Retail' : 'Wholesale'}</button>;
                  })}
                  {['women', 'men', 'kids'].map((dep) => {
                    const on = !!aud.departments?.includes(dep);
                    return <button key={dep} type="button" className={cn(chip(on), 'capitalize')} onClick={() => setAud({ ...aud, departments: on ? aud.departments!.filter((x) => x !== dep) : [...(aud.departments ?? []), dep] })}>{dep}</button>;
                  })}
                  <Select className="h-8 w-auto" value={aud.hasOrdered === undefined ? '' : aud.hasOrdered ? '1' : '0'} onChange={(e) => setAud({ ...aud, hasOrdered: e.target.value === '' ? undefined : e.target.value === '1' })} aria-label="Purchase history">
                    <option value="">Any purchase history</option>
                    <option value="1">Has bought before</option>
                    <option value="0">Never bought</option>
                  </Select>
                </div>
              )}
              <div className="mt-3">
                <Select value={aud.storeIds?.[0] ?? ''} onChange={(e) => setAud({ ...aud, storeIds: e.target.value ? [e.target.value] : undefined })} aria-label="Region">
                  <option value="">Every region</option>
                  {(stores.data ?? []).map((s) => <option key={s.id} value={s.id}>Near {s.name}</option>)}
                </Select>
              </div>
            </div>
            <div>
              <div className="label-caps mb-2 text-muted">When</div>
              <div className="flex flex-wrap items-center gap-1.5">
                <button type="button" aria-pressed={!later} className={chip(!later)} onClick={() => setLater(false)}>Now</button>
                <button type="button" aria-pressed={later} className={chip(later)} onClick={() => setLater(true)}>Later</button>
                {later && <Input type="datetime-local" aria-label="Send at" className="h-8 w-auto" value={toLocalInput(at)} onChange={(e) => setAt(fromLocalInput(e.target.value))} />}
              </div>
              {quietNow && (
                <p className="mt-2 flex items-center gap-1.5 text-[13px] text-muted"><Moon className="size-3.5" strokeWidth={1.5} /> Quiet hours ({d.rules.quietHours?.join('–')}) — it goes out at {fmtDateTime(d.rules.quietUntil!)}.</p>
              )}
              <p className="mt-2 text-[12.5px] text-muted">People who switched off offers never get it{d.rules.maxPerDay || d.rules.maxPerWeek ? `; nobody gets more than ${[d.rules.maxPerDay && `${d.rules.maxPerDay} a day`, d.rules.maxPerWeek && `${d.rules.maxPerWeek} a week`].filter(Boolean).join(' or ')}` : ''}.</p>
            </div>
            {d.pushes.length > 0 && <PastPushes rows={d.pushes} />}
          </div>
          <div>
            <PushPhonePreview message={{ title: t, body: b, image: jpeg(d.image), platform: 'android' }} />
          </div>
        </div>
      )}
    </Dialog>
  );
}

function PastPushes({ rows }: { rows: PushRow[] }) {
  return (
    <div data-testid="product-pushes">
      <div className="label-caps mb-2 text-muted">Sent for this product</div>
      <ul className="divide-y divide-hairline rounded-sm border border-hairline">
        {rows.slice(0, 5).map((r) => (
          <li key={r.id} className="flex items-center gap-3 px-3 py-2 text-[13px]">
            <Chip tone={r.status === 'SENT' ? 'success' : r.status === 'FAILED' ? 'danger' : 'neutral'}>{r.status === 'SENT' ? 'Sent' : r.status.charAt(0) + r.status.slice(1).toLowerCase()}</Chip>
            <span className="min-w-0 flex-1 truncate">{r.title || r.body}</span>
            <span className="tabular text-muted">{fmtNum(r.stats.delivered ?? 0)} delivered · {fmtNum(r.stats.opened ?? 0)} opened</span>
          </li>
        ))}
      </ul>
    </div>
  );
}
