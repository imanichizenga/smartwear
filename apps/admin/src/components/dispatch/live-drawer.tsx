'use client';

import { useState, type ReactNode } from 'react';
import { useQuery } from '@tanstack/react-query';
import { AnimatePresence, motion } from 'motion/react';
import { ArrowUpRight, BatteryLow, BatteryMedium, Bike, CheckCircle2, Crosshair, Gauge, MapPin, Phone, Printer, Route, Star, Wand2, X, XCircle } from 'lucide-react';
import { CallButtons } from '@/components/calls/call-provider';
import { toast } from 'sonner';
import { AppLink } from '@/components/ui/app-link';
import { ActionButton, Button } from '@/components/ui/button';
import { Dialog } from '@/components/ui/dialog';
import { Field, Textarea } from '@/components/ui/field';
import { Tabs } from '@/components/ui/kit';
import { MediaImage } from '@/components/ui/media-image';
import { Checkbox, Chip, Skeleton } from '@/components/ui/primitives';
import { api, ApiError } from '@/lib/api';
import { cn } from '@/lib/cn';
import { fmtAgo, fmtMoney } from '@/lib/format';
import { distanceMeters, fmtDistance, fmtEta } from '@/lib/geo';
import { PROBLEM_LABEL, type Problem } from '@/lib/live-ops';
import { jobLabel, jobTone, PAYMENT_LABEL, paymentTone, presenceLabel, VEHICLES, type DispatchBoard, type LiveJobDetail, type RiderAdmin, type RiderSuggestion } from '@/lib/ops';
import { RiderAvatar } from './live-ops';

export type DrawerTab = 'order' | 'client' | 'rider' | 'chat';

const STEP_LABEL: [keyof LiveJobDetail['job']['steps'], string][] = [
  ['accepted', 'Assigned'], ['started', 'Started'], ['at_store', 'At the store'], ['picked_up', 'Picked up'], ['en_route', 'On the way'], ['arrived', 'Arrived'], ['completed', 'Delivered'], ['cancelled', 'Cancelled'],
];

/**
 * Live Operations drawer: one job, with Order / Client / Rider tabs (Chat joins in M6). Opened by a route label,
 * a client pin or a rider. Reads GET /admin/dispatch/jobs/<id>; the parent invalidates ['live-job', id] on that
 * job's socket events, so it stays live without polling.
 */
export function LiveDrawer({ jobId, board, tab, onTab, onClose, canAssign, problems, following, onFollow, onAssign, onAuto, chat }: {
  jobId: string;
  board: DispatchBoard;
  tab: DrawerTab;
  onTab: (t: DrawerTab) => void;
  onClose: () => void;
  canAssign: boolean;
  problems: Problem[];
  following: boolean;
  onFollow: (riderId: string | null) => void;
  onAssign: (riderId: string) => Promise<void>;
  onAuto: () => Promise<void>;
  /** The Chat tab body (M6); omitted → no Chat tab. */
  chat?: ReactNode;
}) {
  const { data: d, refetch } = useQuery({ queryKey: ['live-job', jobId], queryFn: () => api<LiveJobDetail>(`/admin/dispatch/jobs/${jobId}`), staleTime: 30_000 });
  const tabs: { key: DrawerTab; label: string }[] = [
    { key: 'order', label: 'Order' },
    { key: 'client', label: 'Client' },
    { key: 'rider', label: 'Rider' },
    ...(chat ? [{ key: 'chat' as const, label: 'Chat' }] : []),
  ];
  return (
    <aside className="flex h-full w-full flex-col bg-surface" aria-label="Order details" data-testid="live-drawer">
      <header className="border-b border-hairline px-5 pt-4">
        <div className="flex items-start gap-3">
          <div className="min-w-0 flex-1">
            {d ? (
              <>
                <div className="flex flex-wrap items-center gap-2">
                  <h2 className="font-display text-[26px] leading-8 tabular">{d.job.number}</h2>
                  <Chip tone={jobTone(d.job.status)}>{jobLabel(d.job.status, board.mode)}</Chip>
                </div>
                <div className="mt-1 truncate text-[13px] text-muted">
                  {d.job.store.name} → {d.client.area || d.client.name} · {fmtMoney(d.order.total, d.order.currency)}
                  {d.job.etaSeconds != null && !['COMPLETED', 'CANCELLED'].includes(d.job.status) && <> · ETA {fmtEta(d.job.etaSeconds)}</>}
                </div>
              </>
            ) : (
              <>
                <Skeleton className="h-8 w-40" />
                <Skeleton className="mt-2 h-4 w-56" />
              </>
            )}
            {problems.length > 0 && (
              <div className="mt-2 flex flex-wrap gap-1.5">
                {problems.map((p) => <Chip key={p} tone="danger" dot>{PROBLEM_LABEL[p]}</Chip>)}
              </div>
            )}
          </div>
          <Button variant="ghost" size="icon-sm" aria-label="Close" onClick={onClose} icon={<X strokeWidth={1.5} />} />
        </div>
        <Tabs id="live-drawer" tabs={tabs} value={tab} onChange={onTab} className="-mx-3 mt-2" />
      </header>
      <div className="min-h-0 flex-1 overflow-y-auto">
        <AnimatePresence mode="wait" initial={false}>
          <motion.div key={tab} initial={{ opacity: 0, y: 6 }} animate={{ opacity: 1, y: 0 }} exit={{ opacity: 0, y: -4 }} transition={{ duration: 0.18 }} className="h-full">
            {!d ? (
              <DrawerSkeleton />
            ) : tab === 'order' ? (
              <OrderTab d={d} board={board} canAssign={canAssign} onAssign={onAssign} onAuto={onAuto} onChanged={() => void refetch()} />
            ) : tab === 'client' ? (
              <ClientTab d={d} />
            ) : tab === 'rider' ? (
              <RiderTab d={d} following={following} onFollow={onFollow} />
            ) : (
              chat
            )}
          </motion.div>
        </AnimatePresence>
      </div>
    </aside>
  );
}

function DrawerSkeleton() {
  return (
    <div className="space-y-4 p-5">
      {[0, 1, 2].map((i) => (
        <div key={i} className="flex gap-3">
          <Skeleton className="h-16 w-[52px]" />
          <div className="flex-1 space-y-2">
            <Skeleton className="h-4 w-3/4" />
            <Skeleton className="h-3 w-1/2" />
          </div>
        </div>
      ))}
      <Skeleton className="h-24 w-full" />
    </div>
  );
}

function Block({ title, children, aside }: { title: string; children: ReactNode; aside?: ReactNode }) {
  return (
    <section className="border-b border-hairline px-5 py-4 last:border-b-0">
      <div className="mb-2.5 flex items-center justify-between gap-2">
        <h3 className="label-caps text-muted">{title}</h3>
        {aside}
      </div>
      {children}
    </section>
  );
}

/* ------------------------------------------------------------------ Order */
function OrderTab({ d, board, canAssign, onAssign, onAuto, onChanged }: { d: LiveJobDetail; board: DispatchBoard; canAssign: boolean; onAssign: (riderId: string) => Promise<void>; onAuto: () => Promise<void>; onChanged: () => void }) {
  const o = d.order;
  const j = d.job;
  const [step, setStep] = useState<'ARRIVED' | 'COMPLETED' | 'CANCEL' | null>(null);
  const [picking, setPicking] = useState(false);
  const waiting = ['SEARCHING', 'OFFERED', 'NO_RIDER'].includes(j.status);
  const finished = ['COMPLETED', 'CANCELLED'].includes(j.status);
  const canArrive = j.allowed.includes('ARRIVED');
  const canComplete = j.allowed.includes('COMPLETED') || j.status === 'EN_ROUTE';
  return (
    <div>
      <Block title={`Items · ${o.items.reduce((n, i) => n + i.qty, 0)}`}>
        <ul className="space-y-3">
          {o.items.map((i) => (
            <li key={i.id} className="flex gap-3">
              <div className="w-[52px] shrink-0"><MediaImage media={i.image} sizes="52px" /></div>
              <div className="min-w-0 flex-1">
                <div className="truncate text-[13.5px] font-semibold">{i.title}</div>
                <div className="truncate text-xs text-muted">{[i.options, `× ${i.qty}`].filter(Boolean).join(' · ')}</div>
              </div>
              <div className="text-[13px] font-semibold tabular">{fmtMoney(i.lineTotal, o.currency)}</div>
            </li>
          ))}
        </ul>
        <dl className="mt-4 space-y-1.5 border-t border-hairline pt-3 text-[13px]">
          <Row k="Subtotal" v={fmtMoney(o.subtotal, o.currency)} />
          {o.discount > 0 && <Row k="Discount" v={`− ${fmtMoney(o.discount, o.currency)}`} />}
          <Row k="Delivery" v={fmtMoney(o.deliveryFee, o.currency)} />
          <Row k="Total" v={fmtMoney(o.total, o.currency)} strong />
        </dl>
        <div className="mt-3 flex items-center gap-2 text-[13px]">
          <span className="text-muted">{PAYMENT_LABEL[o.payment.method] ?? o.payment.method}</span>
          <Chip tone={paymentTone(o.payment.status)}>{o.payment.status === 'PAID' ? 'Paid' : o.payment.method === 'CASH_ON_DELIVERY' ? `Collect ${fmtMoney(o.total, o.currency)}` : o.payment.status.toLowerCase()}</Chip>
        </div>
      </Block>

      <Block title="Timeline">
        <ol className="relative ml-1.5 border-l border-hairline">
          <TimelineRow label="Placed" at={o.placedAt} done />
          {STEP_LABEL.filter(([k]) => k !== 'cancelled' || j.steps.cancelled).map(([k, label]) => (
            <TimelineRow key={k} label={label} at={j.steps[k]} done={!!j.steps[k]} danger={k === 'cancelled'} />
          ))}
        </ol>
        {j.cancelReason && <p className="mt-2 text-xs text-muted">Reason: {j.cancelReason}</p>}
      </Block>

      {!finished && canAssign && (
        <Block title={waiting ? 'Assign a rider' : 'Actions'} aside={waiting ? <ActionButton size="sm" variant="premium" icon={<Wand2 strokeWidth={1.5} />} onAction={onAuto}>Auto-assign</ActionButton> : undefined}>
          {(waiting || picking) && <RiderPicker board={board} jobId={j.jobId} storeId={j.store.id} currentRiderId={j.rider?.id ?? null} onAssign={async (rid) => { await onAssign(rid); setPicking(false); onChanged(); }} />}
          <div className={cn('flex flex-wrap gap-2', (waiting || picking) && 'mt-3')}>
            {!waiting && !picking && j.allowed.includes('SEARCHING') && <Button size="sm" variant="secondary" icon={<Bike strokeWidth={1.5} />} onClick={() => setPicking(true)}>Reassign</Button>}
            {j.rider && board.jobs.filter((x) => x.rider?.id === j.rider!.id).length > 1 && (
              <ActionButton size="sm" variant="secondary" icon={<Route strokeWidth={1.5} />} onAction={async () => {
                try {
                  const plan = await api<{ stops: unknown[]; source: string }>(`/admin/dispatch/riders/${j.rider!.id}/optimise`, { method: 'POST' });
                  toast.success(`Route optimised · ${plan.stops.length} stops${plan.source === 'google' ? ' (Google Route Optimization)' : ''}`);
                  onChanged();
                } catch (e) {
                  toast.error(e instanceof ApiError ? e.message : 'Could not optimise the route');
                }
              }}>Optimise route</ActionButton>
            )}
            {canArrive && <Button size="sm" variant="secondary" icon={<MapPin strokeWidth={1.5} />} onClick={() => setStep('ARRIVED')}>Mark arrived</Button>}
            {canComplete && <Button size="sm" variant="secondary" icon={<CheckCircle2 strokeWidth={1.5} />} onClick={() => setStep('COMPLETED')}>Mark complete</Button>}
            {j.allowed.includes('CANCELLED') && <Button size="sm" variant="danger" icon={<XCircle strokeWidth={1.5} />} onClick={() => setStep('CANCEL')}>Cancel</Button>}
          </div>
        </Block>
      )}

      <div className="flex flex-wrap items-center justify-between gap-2 px-5 py-4">
        <a href={`/api/v1/admin/orders/${o.id}/label.pdf`} target="_blank" rel="noreferrer" className="inline-flex h-8 items-center gap-1.5 rounded-sm border border-ink/18 bg-surface px-3 text-[13px] font-semibold hover:border-ink/40">
          <Printer className="size-4" strokeWidth={1.5} /> Print label
        </a>
        <AppLink href={`/orders/${o.id}`} icon={<ArrowUpRight strokeWidth={1.5} />} className="text-[13px] font-semibold text-muted hover:text-ink">Open order</AppLink>
      </div>
      <StepDialog step={step} d={d} onClose={() => setStep(null)} onDone={onChanged} />
    </div>
  );
}

function Row({ k, v, strong }: { k: string; v: string; strong?: boolean }) {
  return (
    <div className={cn('flex justify-between gap-3', strong ? 'pt-1 text-[14px] font-semibold' : 'text-muted')}>
      <dt>{k}</dt>
      <dd className={cn('tabular', !strong && 'text-ink')}>{v}</dd>
    </div>
  );
}

function TimelineRow({ label, at, done, danger }: { label: string; at: string | null | undefined; done: boolean; danger?: boolean }) {
  return (
    <li className="relative pb-3 pl-4 last:pb-0">
      <span className={cn('absolute -left-[5px] top-1 size-2.5 rounded-full border-2 border-surface', done ? (danger ? 'bg-danger' : 'bg-ink') : 'bg-hairline')} aria-hidden />
      <div className="flex items-baseline justify-between gap-2 text-[13px]">
        <span className={cn(done ? 'font-semibold' : 'text-subtle')}>{label}</span>
        <span className="text-xs text-muted tabular" suppressHydrationWarning>{at ? new Date(at).toLocaleTimeString('en-GB', { hour: '2-digit', minute: '2-digit' }) : ''}</span>
      </div>
    </li>
  );
}

/** Riders ranked by road travel time to the store with traffic (Maps §4, Routes matrix); until that answers — or
 *  if it fails — idle riders by straight-line distance, as before. */
function RiderPicker({ board, jobId, storeId, currentRiderId, onAssign }: { board: DispatchBoard; jobId: string; storeId: string; currentRiderId: string | null; onAssign: (riderId: string) => Promise<void> }) {
  const store = board.stores.find((s) => s.id === storeId);
  const ranked = useQuery({ queryKey: ['admin', 'dispatch', 'suggest', jobId, currentRiderId], queryFn: () => api<{ items: RiderSuggestion[] }>(`/admin/dispatch/jobs/${jobId}/riders`), staleTime: 30_000 });
  const byId = new Map(board.riders.map((r) => [r.id, r]));
  const choices: { id: string; name: string; r?: RiderAdmin; d: number | null; s: RiderSuggestion | null }[] = ranked.data
    ? ranked.data.items.map((s) => ({ id: s.riderId, name: s.name, r: byId.get(s.riderId), d: s.straightMeters, s })).slice(0, 5)
    : board.riders
        .filter((r) => r.presence === 'IDLE' && r.location && r.id !== currentRiderId)
        .map((r) => ({ id: r.id, name: r.name, r, d: store ? distanceMeters(store.location, r.location!) : 0, s: null }))
        .sort((a, b) => a.d - b.d)
        .slice(0, 5);
  if (choices.length === 0) return <p className="text-[13px] text-muted">{ranked.isLoading ? 'Checking riders…' : ranked.isError ? 'Could not load rider suggestions.' : 'No approved rider available.'}</p>;
  return (
    <ul className="divide-y divide-hairline" data-ranked={ranked.data ? 'travel-time' : 'distance'}>
      {choices.map(({ id, name, r, d, s }) => (
        <li key={id} className="flex items-center gap-3 py-2.5">
          {r && <RiderAvatar r={r} size={32} />}
          <div className="min-w-0 flex-1">
            <div className="truncate text-[13px] font-semibold">{name}</div>
            <div className="flex items-center gap-2 text-xs text-muted">
              {s?.travelSeconds != null ? (
                <span title={`${fmtDistance(d)} in a straight line${s.source === 'estimate' ? ' · estimated' : ' · with traffic'}`}>{fmtEta(s.travelSeconds)} to store{s.source === 'estimate' ? ' (est.)' : ''}</span>
              ) : (
                <span>{d == null ? 'Location unavailable' : `${fmtDistance(d)} from store`}</span>
              )}
              {s && s.activeJobs > 0 && <span>· {s.activeJobs} on hand</span>}
              {r && <span className="flex items-center gap-0.5"><Star className="size-3 fill-accent text-accent" strokeWidth={0} /> {r.rating.toFixed(1)}</span>}
            </div>
          </div>
          <ActionButton size="sm" variant="secondary" icon={<Bike strokeWidth={1.5} />} onAction={() => onAssign(id)}>Assign</ActionButton>
        </li>
      ))}
    </ul>
  );
}

/** Mark arrived / complete / cancel — always with a reason (it lands on the order timeline). */
function StepDialog({ step, d, onClose, onDone }: { step: 'ARRIVED' | 'COMPLETED' | 'CANCEL' | null; d: LiveJobDetail; onClose: () => void; onDone: () => void }) {
  const [reason, setReason] = useState('');
  const [cash, setCash] = useState(false);
  const cod = d.order.payment.method === 'CASH_ON_DELIVERY' && d.order.payment.status !== 'PAID';
  const title = step === 'ARRIVED' ? 'Mark as arrived' : step === 'COMPLETED' ? 'Mark as delivered' : 'Cancel this delivery';
  const submit = async () => {
    try {
      if (step === 'CANCEL') await api(`/admin/orders/${d.order.id}/actions`, { body: { action: 'cancel', reason } });
      else await api(`/admin/dispatch/jobs/${d.job.jobId}/advance`, { body: { to: step, reason, cashCollected: cash } });
      toast.success(step === 'CANCEL' ? `${d.job.number} cancelled` : step === 'ARRIVED' ? `${d.job.number} marked arrived` : `${d.job.number} delivered`);
      setReason('');
      setCash(false);
      onClose();
      onDone();
    } catch (e) {
      toast.error(e instanceof ApiError ? e.message : 'Could not update the delivery');
    }
  };
  return (
    <Dialog
      open={step != null}
      onOpenChange={(v) => !v && onClose()}
      size="sm"
      title={title}
      description={step === 'CANCEL' ? 'The customer and the rider are told right away.' : 'For when the rider can’t — the reason goes on the order timeline.'}
      footer={
        <>
          <Button variant="ghost" onClick={onClose}>Back</Button>
          <ActionButton variant={step === 'CANCEL' ? 'danger' : 'primary'} disabled={reason.trim().length < 3 || (step === 'COMPLETED' && cod && !cash)} onAction={submit}>
            {step === 'CANCEL' ? 'Cancel delivery' : 'Confirm'}
          </ActionButton>
        </>
      }
    >
      <Field label="Reason" help="At least 3 characters.">
        {(id, describedBy) => <Textarea id={id} aria-describedby={describedBy} value={reason} onChange={(e) => setReason(e.target.value)} rows={3} maxLength={240} placeholder={step === 'CANCEL' ? 'Customer asked to cancel' : 'Rider’s phone died at the gate'} autoFocus />}
      </Field>
      {step === 'COMPLETED' && cod && (
        <div className="mt-4">
          <Checkbox checked={cash} onCheckedChange={(v) => setCash(v === true)} label={`The rider collected ${fmtMoney(d.order.total, d.order.currency)} in cash`} />
        </div>
      )}
    </Dialog>
  );
}

/* ------------------------------------------------------------------ Client */
function ClientTab({ d }: { d: LiveJobDetail }) {
  const c = d.client;
  return (
    <div>
      <div className="flex items-center gap-3 px-5 py-4">
        <span className="flex size-11 items-center justify-center rounded-full bg-ink font-display text-lg text-on-ink">{c.name.slice(0, 1) || '·'}</span>
        <div className="min-w-0 flex-1">
          <div className="truncate font-display text-xl leading-7">{c.name || 'Customer'}</div>
          <div className="text-[13px] text-muted">{c.pastOrders === 0 ? 'First order' : `${c.pastOrders} past order${c.pastOrders === 1 ? '' : 's'}`}</div>
        </div>
      </div>
      <Block title="Phone">
        {c.phone ? (
          <div className="flex items-center justify-between gap-3">
            <span className="font-semibold tabular">{c.phone}</span>
            <CallButtons orderId={d.order.id} to="customer" name={c.name} phone={c.phone} />
          </div>
        ) : (
          <p className="text-[13px] text-muted">No phone on this order.</p>
        )}
      </Block>
      <Block title="Drop-off">
        <p className="text-[13.5px] font-semibold">{c.address || c.area || 'Pin on the map'}</p>
        {c.area && c.address && <p className="text-[13px] text-muted">{c.area}</p>}
        {c.landmark && <p className="mt-2 rounded-sm bg-accent-soft/60 px-3 py-2 text-[13px]"><span className="font-semibold">Landmark:</span> {c.landmark}</p>}
        <a href={`https://www.google.com/maps/search/?api=1&query=${c.location.lat},${c.location.lng}`} target="_blank" rel="noreferrer" className="mt-3 inline-flex items-center gap-1 text-[13px] font-semibold text-muted hover:text-ink">
          Open in Google Maps <ArrowUpRight className="size-3.5" strokeWidth={1.5} />
        </a>
      </Block>
      {c.id && (
        <div className="px-5 py-4">
          <AppLink href={`/customers/${c.id}`} icon={<ArrowUpRight strokeWidth={1.5} />} className="text-[13px] font-semibold text-muted hover:text-ink">Customer profile</AppLink>
        </div>
      )}
    </div>
  );
}

/* ------------------------------------------------------------------ Rider */
function RiderTab({ d, following, onFollow }: { d: LiveJobDetail; following: boolean; onFollow: (riderId: string | null) => void }) {
  const r = d.rider;
  if (!r) return <p className="px-5 py-6 text-[13px] text-muted">No rider yet — assign one from the Order tab.</p>;
  return <RiderDetail r={r} following={following} onFollow={onFollow} orderId={d.order.id} />;
}

type RiderDetailData = RiderAdmin & Partial<Pick<NonNullable<LiveJobDetail['rider']>, 'speedMps' | 'battery' | 'lastSeenAt' | 'today'>>;

/** Also used for a rider opened from the map with no job (Live Operations → rider pin). */
export function RiderDetail({ r, following, onFollow, orderId }: { r: RiderDetailData; following: boolean; onFollow: (riderId: string | null) => void; orderId?: string }) {
  const battery = r.battery ?? r.location?.battery ?? null;
  const speed = r.speedMps ?? r.location?.speed ?? null;
  const seen = r.lastSeenAt ?? r.location?.at ?? null;
  return (
    <div>
      <div className="flex items-center gap-3 px-5 py-4">
        <RiderAvatar r={r} size={52} />
        <div className="min-w-0 flex-1">
          <div className="truncate font-display text-xl leading-7">{r.name}</div>
          <div className="truncate text-[13px] text-muted">{r.vehicle ? `${VEHICLES[r.vehicle.type] ?? r.vehicle.type}${r.vehicle.color ? ` · ${r.vehicle.color}` : ''}` : 'No vehicle'}</div>
          {r.vehicle?.plate && <span className="mt-1 inline-block rounded-xs border border-accent/40 bg-accent-soft px-1.5 font-mono text-[12px] tracking-wider">{r.vehicle.plate}</span>}
        </div>
        <Chip tone={r.presence === 'IDLE' ? 'success' : r.presence === 'OFFLINE' ? 'neutral' : 'ink'} dot>{presenceLabel[r.presence]}</Chip>
      </div>
      <div className="grid grid-cols-3 gap-2 border-y border-hairline px-5 py-4">
        <Metric icon={<Star className="size-3.5 fill-accent text-accent" strokeWidth={0} />} label="Rating" value={r.rating.toFixed(1)} />
        <Metric icon={<Gauge className="size-3.5" strokeWidth={1.5} />} label="Speed" value={speed == null ? '—' : `${Math.round(speed * 3.6)} km/h`} />
        <Metric
          icon={battery != null && battery < 0.2 ? <BatteryLow className="size-3.5 text-danger" strokeWidth={1.5} /> : <BatteryMedium className="size-3.5" strokeWidth={1.5} />}
          label="Battery"
          value={battery == null ? '—' : `${Math.round(battery * 100)}%`}
          danger={battery != null && battery < 0.2}
        />
      </div>
      <div className="flex flex-wrap items-center gap-2 px-5 py-4">
        {orderId ? (
          <CallButtons orderId={orderId} to="rider" name={r.name} phone={r.phone} />
        ) : (
          <a href={`tel:${r.phone}`} className="inline-flex h-8 items-center gap-1.5 rounded-sm bg-ink px-3 text-[13px] font-semibold text-on-ink hover:bg-ink/88"><Phone className="size-4" strokeWidth={1.5} /> Phone call</a>
        )}
        {r.location && (
          <Button size="sm" variant={following ? 'primary' : 'secondary'} icon={<Crosshair strokeWidth={1.5} />} onClick={() => onFollow(following ? null : r.id)} aria-pressed={following}>
            {following ? 'Following' : 'Follow'}
          </Button>
        )}
        <span className="ml-auto text-xs text-muted" suppressHydrationWarning>{seen ? `Seen ${fmtAgo(seen)}` : 'No location yet'}</span>
      </div>
      {r.today && r.today.length > 0 && (
        <Block title={`Today · ${r.today.length} job${r.today.length === 1 ? '' : 's'}`}>
          <ul className="divide-y divide-hairline">
            {r.today.map((t) => (
              <li key={t.jobId} className="flex items-center justify-between gap-2 py-2 text-[13px]">
                <span className="font-semibold tabular">{t.number}</span>
                <Chip tone={jobTone(t.status)}>{jobLabel(t.status)}</Chip>
                <span className="ml-auto tabular text-muted">{fmtMoney(t.earning)}</span>
              </li>
            ))}
          </ul>
        </Block>
      )}
      <div className="px-5 py-4">
        <AppLink href={`/riders/${r.id}`} icon={<ArrowUpRight strokeWidth={1.5} />} className="text-[13px] font-semibold text-muted hover:text-ink">Rider profile</AppLink>
      </div>
    </div>
  );
}

function Metric({ icon, label, value, danger }: { icon: ReactNode; label: string; value: string; danger?: boolean }) {
  return (
    <div>
      <div className="flex items-center gap-1 text-[11px] font-semibold text-muted">{icon} {label}</div>
      <div className={cn('mt-1 font-display text-[20px] leading-6 tabular', danger && 'text-danger')}>{value}</div>
    </div>
  );
}
