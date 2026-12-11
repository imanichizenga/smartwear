'use client';

import { useEffect, useMemo, useRef, useState } from 'react';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { AnimatePresence, motion } from 'motion/react';
import { ArrowUpRight, Check, CheckCheck, CircleAlert, Clock, Lock, MapPin, MessagesSquare, SendHorizonal, UserPlus } from 'lucide-react';
import { toast } from 'sonner';
import { BrandMark } from '@/components/brand/BrandMark';
import { merge } from '@/components/sell/support';
import { ActionButton, Button } from '@/components/ui/button';
import { MediaImage } from '@/components/ui/media-image';
import { EmptyState, Skeleton } from '@/components/ui/primitives';
import { useCan } from '@/lib/admin-context';
import { api, ApiError } from '@/lib/api';
import { cn } from '@/lib/cn';
import { fmtAgo, fmtDate } from '@/lib/format';
import { useRealtime, type RealtimeEmit } from '@/lib/realtime';
import type { MediaOut } from '@/lib/types';

export type Role = 'customer' | 'rider' | 'staff' | 'system';
export interface ChatMsg {
  id: number | null;
  clientId?: string | null;
  sender: Role;
  name: string;
  body: string;
  media: MediaOut | null;
  at: string;
  kind?: 'text' | 'image' | 'location' | 'event';
  data?: { event?: string; rider?: string; staff?: string; lat?: number; lng?: number; label?: string } | null;
  state?: 'pending' | 'failed';
}
export interface OrderThread {
  id: string;
  orderNumber: string | null;
  canReply: boolean;
  joined: boolean;
  customer: { name: string; phone: string | null } | null;
  participants: { customer: { name: string }; rider: { id: string; name: string } | null; staff: { id: string; name: string }[] };
  readBy: Record<'customer' | 'rider' | 'staff', string | null>;
  window: { open: boolean; closesAt: string | null };
}

const ROLE_LABEL: Record<Exclude<Role, 'system'>, string> = { customer: 'Customer', rider: 'Rider', staff: 'Room Of Jeans' };
/** The three parties' colours, the same on every app: customer = ink, rider = map blue, Room Of Jeans = gold. */
const ROLE_TONE: Record<Exclude<Role, 'system'>, string> = { customer: 'text-ink', rider: 'text-map-rider', staff: 'text-accent' };

const EVENT_LINE: Record<string, (d: NonNullable<ChatMsg['data']>) => string> = {
  assigned: (d) => `${d.rider ?? 'A rider'} is delivering this order`,
  started: (d) => `${d.rider ?? 'The rider'} started the delivery`,
  arrived: (d) => `${d.rider ?? 'The rider'} has arrived`,
  delivered: () => 'Delivered',
  cancelled: () => 'The delivery was cancelled',
  joined: (d) => `${d.staff ?? 'Someone'} from Room Of Jeans joined`,
};

const newClientId = () => `a-${Date.now()}-${Math.random().toString(36).slice(2, 10)}`;

export function RoleLabel({ role, name }: { role: Exclude<Role, 'system'>; name: string }) {
  return (
    <span className={cn('inline-flex items-center gap-1 text-[11px] font-semibold', ROLE_TONE[role])} data-role={role}>
      {role === 'staff' && <BrandMark size={12} />}
      {name}
      <span className="font-normal text-muted">· {ROLE_LABEL[role]}</span>
    </span>
  );
}

/**
 * The order's 3-party chat (customer, rider, Room Of Jeans) — Live Operations → Chat and the order page.
 * Reading never joins; Join (or the first message) adds "<name> from Room Of Jeans joined" for everyone.
 * Live from `thread.<id>`; a (re)connect refetches, nothing polls.
 */
export function OrderChat({ orderId, className }: { orderId: string; className?: string }) {
  const qc = useQueryClient();
  const canDispatch = useCan('dispatch.assign');
  const canSupport = useCan('support.chat');
  const canWrite = canDispatch || canSupport;
  const head = useQuery({ queryKey: ['order-chat', orderId], queryFn: () => api<{ thread: OrderThread | null }>(`/admin/orders/${orderId}/chat`) });
  const thread = head.data?.thread ?? null;
  const join = async () => {
    try {
      const r = await api<{ thread: OrderThread }>(`/admin/orders/${orderId}/chat`, { body: { join: true } });
      qc.setQueryData(['order-chat', orderId], r);
    } catch (e) {
      toast.error(e instanceof ApiError ? e.message : 'Could not join the chat');
    }
  };
  if (head.isPending) {
    return (
      <div className={cn('space-y-3 p-5', className)}>
        {[0, 1, 2].map((i) => <Skeleton key={i} className={cn('h-10', i % 2 ? 'ml-auto w-2/3' : 'w-3/4')} />)}
      </div>
    );
  }
  if (!thread) {
    return (
      <EmptyState
        icon={<MessagesSquare />}
        title="No chat yet"
        body="The chat opens when a rider is assigned, with the customer and the rider in it. You can start it now and they’ll see your message."
        action={canWrite ? <ActionButton size="sm" variant="secondary" icon={<UserPlus strokeWidth={1.5} />} onAction={join}>Start chat</ActionButton> : undefined}
      />
    );
  }
  return <Conversation key={thread.id} orderId={orderId} thread={thread} canWrite={canWrite} onJoin={join} className={className} />;
}

function Conversation({ orderId, thread, canWrite, onJoin, className }: { orderId: string; thread: OrderThread; canWrite: boolean; onJoin: () => Promise<void>; className?: string }) {
  const qc = useQueryClient();
  const [msgs, setMsgs] = useState<ChatMsg[]>([]);
  const [text, setText] = useState('');
  const [readBy, setReadBy] = useState(thread.readBy);
  // Each typing event is a new object, which restarts the 4 s timer below.
  const [typing, setTyping] = useState<{ by: Role; name: string } | null>(null);
  const lastTyping = useRef(0);
  const emitter = useRef<RealtimeEmit | null>(null);
  const end = useRef<HTMLDivElement>(null);
  const q = useQuery({ queryKey: ['thread', thread.id], queryFn: () => api<{ thread: OrderThread; items: ChatMsg[] }>(`/chat/threads/${thread.id}/messages`, { query: { limit: 80 } }) });
  const [syncedFrom, setSyncedFrom] = useState<unknown>(null);
  if (q.data && syncedFrom !== q.data) {
    setSyncedFrom(q.data);
    setMsgs((cur) => merge(cur.filter((m) => m.id == null), q.data!.items));
    setReadBy(q.data.thread.readBy);
  }
  // Participants, joined and the window come from the head query (refreshed on join and on each event line).
  const t = thread;
  useRealtime(
    [`thread.${thread.id}`],
    (e) => {
      if (e.type === 'chat.message') {
        const m = e.message as ChatMsg;
        setMsgs((l) => merge(l, [m]));
        if (typing && m.sender === typing.by) setTyping(null);
        if (m.sender !== 'staff') void api(`/chat/threads/${thread.id}/read`, { body: {} }).catch(() => {});
        if (m.kind === 'event') void qc.invalidateQueries({ queryKey: ['order-chat', orderId] });
      } else if (e.type === 'chat.read') {
        const by = e.by as 'customer' | 'rider' | 'staff';
        setReadBy((r) => ({ ...r, [by]: String(e.at) }));
      } else if (e.type === 'chat.typing' && e.by !== 'staff') {
        setTyping({ by: e.by as Role, name: String(e.name ?? '') });
      }
    },
    { emitter, onOpen: () => void q.refetch() },
  );
  useEffect(() => {
    if (!typing) return;
    const h = setTimeout(() => setTyping(null), 4000);
    return () => clearTimeout(h);
  }, [typing]);
  useEffect(() => {
    end.current?.scrollIntoView({ behavior: 'smooth', block: 'end' }); // scrollIntoView returns a Promise in current Chrome — never return it as the cleanup
  }, [msgs.length]);
  const days = useMemo(() => msgs.map((m, i) => i === 0 || new Date(msgs[i - 1]!.at).toDateString() !== new Date(m.at).toDateString()), [msgs]);

  const send = async (body: string, retry?: ChatMsg) => {
    const clean = body.trim();
    if (!clean) return;
    const clientId = retry?.clientId ?? newClientId();
    const local: ChatMsg = { id: null, clientId, sender: 'staff', name: 'You', body: clean, media: null, at: new Date().toISOString(), kind: 'text', state: 'pending' };
    setMsgs((l) => [...l.filter((m) => m.clientId !== clientId || m.id != null), local]);
    if (!retry) setText('');
    try {
      const m = await api<ChatMsg>(`/chat/threads/${thread.id}/messages`, { body: { body: clean, clientId } });
      setMsgs((l) => merge(l.filter((x) => !(x.id == null && x.clientId === clientId)), [m]));
      if (!t.joined) void qc.invalidateQueries({ queryKey: ['order-chat', orderId] });
    } catch (e) {
      setMsgs((l) => l.map((x) => (x.id == null && x.clientId === clientId ? { ...x, state: 'failed' } : x)));
      toast.error(e instanceof ApiError ? e.message : 'Message not sent');
    }
  };
  const onType = (v: string) => {
    setText(v);
    if (v.trim() && Date.now() - lastTyping.current > 2000) {
      lastTyping.current = Date.now();
      emitter.current?.({ type: 'chat.typing', threadId: thread.id });
    }
  };

  return (
    <div className={cn('flex h-full min-h-0 flex-col', className)} data-testid="order-chat">
      <div className="flex flex-wrap items-center gap-x-3 gap-y-1 border-b border-hairline px-5 py-2.5">
        <RoleLabel role="customer" name={t.participants.customer.name} />
        {t.participants.rider && <RoleLabel role="rider" name={t.participants.rider.name.split(' ')[0]!} />}
        {t.participants.staff.map((s) => <RoleLabel key={s.id} role="staff" name={s.name} />)}
      </div>
      <div className="min-h-0 flex-1 overflow-y-auto bg-canvas px-4 py-4">
        {q.isPending ? (
          <div className="space-y-3">{[0, 1, 2].map((i) => <Skeleton key={i} className={cn('h-10', i % 2 ? 'ml-auto w-2/3' : 'w-3/4')} />)}</div>
        ) : (
          <div className="grid gap-1.5">
            {msgs.length === 0 && <p className="py-10 text-center text-sm text-muted">No messages yet.</p>}
            <AnimatePresence initial={false}>
              {msgs.map((m, i) => {
                if (m.kind === 'event' || m.sender === 'system') {
                  const line = m.data?.event && EVENT_LINE[m.data.event] ? EVENT_LINE[m.data.event]!(m.data) : m.body;
                  return (
                    <motion.div key={m.id ?? i} layout initial={{ opacity: 0 }} animate={{ opacity: 1 }} className="flex flex-col items-center">
                      {days[i] && <div className="label-caps my-3 text-subtle">{fmtDate(m.at)}</div>}
                      <span className="my-1 inline-flex items-center gap-1.5 rounded-full bg-surface px-3 py-1 text-[11.5px] text-muted shadow-[0_1px_0_var(--sw-hairline)]" data-event={m.data?.event}>
                        {m.data?.event === 'joined' && <BrandMark size={12} />}
                        {line}
                        <span className="text-subtle" suppressHydrationWarning>· {new Date(m.at).toLocaleTimeString('en-GB', { hour: '2-digit', minute: '2-digit' })}</span>
                      </span>
                    </motion.div>
                  );
                }
                const mine = m.sender === 'staff';
                const prev = msgs[i - 1];
                const showName = days[i] || prev?.sender !== m.sender || prev?.name !== m.name || prev?.kind === 'event';
                const role = m.sender as Exclude<Role, 'system'>;
                return (
                  <motion.div key={m.id ?? m.clientId ?? i} layout initial={{ opacity: 0, y: 8, scale: 0.98 }} animate={{ opacity: 1, y: 0, scale: 1 }} transition={{ type: 'spring', stiffness: 420, damping: 32 }} className={cn('flex flex-col', mine ? 'items-end' : 'items-start')}>
                    {days[i] && <div className="label-caps my-3 self-center text-subtle">{fmtDate(m.at)}</div>}
                    {showName && <span className="mb-0.5 mt-1 px-1"><RoleLabel role={role} name={m.name.split(' · ')[0]!} /></span>}
                    <div className={cn('max-w-[82%] whitespace-pre-wrap rounded-lg px-3.5 py-2 text-sm leading-6', mine ? 'rounded-br-xs bg-ink text-on-ink' : 'rounded-bl-xs bg-surface shadow-[0_1px_0_var(--sw-hairline)]', role === 'rider' && 'shadow-[inset_2px_0_0_var(--sw-map-rider),0_1px_0_var(--sw-hairline)]', m.state === 'pending' && 'opacity-70')}>
                      {m.media && <MediaImage media={m.media} className="mb-1.5 w-48" sizes="192px" />}
                      {m.kind === 'location' && m.data?.lat != null ? <LocationCard d={m.data} mine={mine} /> : m.body}
                    </div>
                    <span className="mt-0.5 flex items-center gap-1 px-1 text-[10px] text-subtle" suppressHydrationWarning>
                      {fmtAgo(m.at)}
                      {mine && <Ticks m={m} readBy={readBy} />}
                      {m.state === 'failed' && <button type="button" className="font-semibold text-danger underline" onClick={() => void send(m.body, m)}>Retry</button>}
                    </span>
                  </motion.div>
                );
              })}
            </AnimatePresence>
            {typing && (
              <div className="mt-1 w-fit rounded-lg rounded-bl-xs bg-surface px-3.5 py-2 text-[13px] text-muted shadow-[0_1px_0_var(--sw-hairline)]" aria-live="polite">
                <span className={ROLE_TONE[typing.by as Exclude<Role, 'system'>]}>{typing.name || ROLE_LABEL[typing.by as Exclude<Role, 'system'>]}</span> is typing…
              </div>
            )}
            <div ref={end} />
          </div>
        )}
      </div>
      {!t.window.open || !t.canReply ? (
        <p className="flex items-center justify-center gap-1.5 border-t border-hairline p-4 text-center text-[13px] text-muted"><Lock className="size-3.5" strokeWidth={1.5} /> This chat closed after the delivery — it stays here to read.</p>
      ) : !canWrite ? (
        <p className="border-t border-hairline p-4 text-center text-[13px] text-muted">You can read this chat. Writing needs the dispatch or support permission.</p>
      ) : !t.joined ? (
        <div className="flex items-center gap-3 border-t border-hairline px-5 py-3">
          <p className="flex-1 text-[13px] text-muted">The customer and the rider will see that you joined.</p>
          <ActionButton size="sm" icon={<UserPlus strokeWidth={1.5} />} onAction={onJoin}>Join chat</ActionButton>
        </div>
      ) : (
        <form className="flex items-end gap-2 border-t border-hairline p-3" onSubmit={(e) => { e.preventDefault(); void send(text); }}>
          <textarea
            value={text}
            onChange={(e) => onType(e.target.value)}
            onKeyDown={(e) => { if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); void send(text); } }}
            rows={1}
            placeholder="Message the customer and the rider…"
            aria-label="Message"
            className="max-h-40 min-h-10 flex-1 resize-none rounded-sm border border-hairline bg-surface px-3 py-2 text-sm outline-none focus:border-ink"
          />
          <Button type="submit" size="icon" aria-label="Send" disabled={!text.trim()} icon={<SendHorizonal strokeWidth={1.5} />} />
        </form>
      )}
    </div>
  );
}

/** Sent ✓; read by everyone else in the chat ✓✓ gold; the tooltip says who has read it. */
function Ticks({ m, readBy }: { m: ChatMsg; readBy: OrderThread['readBy'] }) {
  if (m.state === 'pending') return <Clock className="size-3 text-subtle" strokeWidth={2} aria-label="Sending" />;
  if (m.state === 'failed') return <CircleAlert className="size-3 text-danger" strokeWidth={2} aria-label="Not sent" />;
  const readers = (['customer', 'rider'] as const).filter((k) => readBy[k] && new Date(m.at) <= new Date(readBy[k]!));
  const label = readers.length ? `Read by ${readers.map((r) => ROLE_LABEL[r].toLowerCase()).join(' and ')}` : 'Sent';
  return readers.length === 2 ? <CheckCheck className="size-3.5 text-accent" strokeWidth={2} aria-label={label} /> : readers.length === 1 ? <CheckCheck className="size-3.5 text-subtle" strokeWidth={2} aria-label={label} /> : <Check className="size-3.5 text-subtle" strokeWidth={2} aria-label={label} />;
}

function LocationCard({ d, mine }: { d: NonNullable<ChatMsg['data']>; mine: boolean }) {
  return (
    <a href={`https://www.google.com/maps/search/?api=1&query=${d.lat},${d.lng}`} target="_blank" rel="noreferrer" className="flex min-w-48 items-center gap-2.5" data-testid="location-card">
      <span className={cn('flex size-9 shrink-0 items-center justify-center rounded-full', mine ? 'bg-on-ink/15' : 'bg-ink text-on-ink')}><MapPin className="size-4" strokeWidth={1.75} /></span>
      <span className="min-w-0 flex-1">
        <span className="block truncate font-semibold">{d.label || 'Shared location'}</span>
        <span className={cn('block text-xs tabular', mine ? 'text-on-ink/70' : 'text-muted')}>{d.lat!.toFixed(5)}, {d.lng!.toFixed(5)}</span>
      </span>
      <ArrowUpRight className="size-3.5 opacity-60" strokeWidth={1.5} />
    </a>
  );
}
