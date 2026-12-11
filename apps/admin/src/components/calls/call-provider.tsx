'use client';

import { createContext, useCallback, useContext, useEffect, useRef, useState, type ReactNode } from 'react';
import { useQuery } from '@tanstack/react-query';
import { AnimatePresence, motion, useReducedMotion } from 'motion/react';
import { Mic, MicOff, Phone, PhoneIncoming, PhoneOff, Smartphone, X } from 'lucide-react';
import { toast } from 'sonner';
import { BrandMark } from '@/components/brand/BrandMark';
import { Button } from '@/components/ui/button';
import { api, ApiError } from '@/lib/api';
import { cn } from '@/lib/cn';
import { useRealtime, type RealtimeEvent } from '@/lib/realtime';
import { useNow } from '@/lib/use-now';

/**
 * Milestone 7 — in-app calls from the browser (Live Operations drawer, order page). `POST /v1/calls` checks that the
 * order is active and returns a LiveKit join token, or — when calls are disabled or "Phone call" is chosen — a `tel`
 * number (the call is logged on the order either way). Signalling arrives on the realtime socket (`call.ringing`,
 * `accepted`, `declined`, `ended`, `missed`); calls to "Room Of Jeans" ring the assigned staff member's browser
 * (`admin.<id>`, joined by the server) or everyone on `dispatch`.
 *
 * One call at a time; the panel floats bottom-right above every screen. Only microphone audio is published.
 */

type Party = 'customer' | 'rider' | 'staff';
type Phase = 'idle' | 'outgoing' | 'incoming' | 'connecting' | 'active' | 'ended';
type Outcome = 'ended' | 'declined' | 'noAnswer' | 'missed' | 'failed' | 'micDenied';

interface CallState {
  phase: Phase;
  id?: string;
  orderId?: string;
  orderNumber?: string;
  otherRole: Party;
  otherName: string;
  phone?: string | null;
  ringing?: boolean;
  muted?: boolean;
  acceptedAt?: number;
  outcome?: Outcome;
}

interface Join {
  url: string;
  token: string;
}
interface CallOut {
  id: string;
  mode: 'in_app' | 'native';
  orderId: string;
  orderNumber: string;
  other: { role: Party; name: string; phone: string | null };
  tel?: string | null;
  join?: Join;
  ringTimeoutSeconds?: number;
}

export interface StartCall {
  orderId: string;
  to: Party;
  name: string;
  phone?: string | null;
  native?: boolean;
}

interface CallsApi {
  /** In-app calls are switched on (Settings → In-app calls → LiveKit). */
  enabled: boolean;
  busy: boolean;
  start: (c: StartCall) => Promise<void>;
}

const Ctx = createContext<CallsApi>({ enabled: false, busy: false, start: async () => {} });
export const useCalls = () => useContext(Ctx);

const ROLE_LABEL: Record<Party, string> = { customer: 'Customer', rider: 'Rider', staff: 'Room Of Jeans' };
const ROLE_TONE: Record<Party, string> = { customer: 'text-ink border-ink/25 bg-ink/5', rider: 'text-map-rider border-map-rider/35 bg-map-rider/10', staff: 'text-accent border-accent/35 bg-accent/10' };
const OUTCOME: Record<Outcome, string> = { ended: 'Call ended', declined: 'Call declined', noAnswer: 'No answer', missed: 'Missed call', failed: 'Couldn’t connect the call', micDenied: 'Allow the microphone to call in the browser' };

const IDLE: CallState = { phase: 'idle', otherRole: 'customer', otherName: '' };

/** The LiveKit room, loaded on first use (keeps livekit-client out of every other page's bundle). */
interface Media {
  room: import('livekit-client').Room;
  audio: HTMLMediaElement[];
}

async function connectMedia(join: Join, onRemoteLeft: () => void, onLost: () => void): Promise<Media> {
  const lk = await import('livekit-client');
  const room = new lk.Room({ adaptiveStream: false, dynacast: false });
  const media: Media = { room, audio: [] };
  room
    .on(lk.RoomEvent.TrackSubscribed, (track) => {
      if (track.kind !== lk.Track.Kind.Audio) return;
      const el = track.attach();
      el.dataset.swCall = '1';
      document.body.appendChild(el);
      media.audio.push(el);
    })
    .on(lk.RoomEvent.ParticipantDisconnected, () => {
      if (room.remoteParticipants.size === 0) onRemoteLeft();
    })
    .on(lk.RoomEvent.Disconnected, (reason) => {
      if (reason !== lk.DisconnectReason.CLIENT_INITIATED) onLost();
    });
  await room.connect(join.url, join.token);
  await room.localParticipant.setMicrophoneEnabled(true);
  return media;
}

async function closeMedia(m: Media | null) {
  if (!m) return;
  m.audio.forEach((el) => el.remove());
  await m.room.disconnect().catch(() => {});
}

function dial(phone?: string | null) {
  if (phone) window.location.href = `tel:${phone}`;
}

export function CallProvider({ children }: { children: ReactNode }) {
  const cfg = useQuery({
    queryKey: ['config-public'],
    queryFn: async () => (await fetch('/api/v1/config/public', { credentials: 'same-origin', cache: 'no-store' })).json() as Promise<{ calls?: { provider?: string; ringTimeoutSeconds?: number } }>,
    staleTime: 5 * 60_000,
  });
  const enabled = cfg.data?.calls?.provider === 'livekit';
  const ringSeconds = cfg.data?.calls?.ringTimeoutSeconds ?? 30;
  const [st, setSt] = useState<CallState>(IDLE);
  const cur = useRef(st);
  const media = useRef<Media | null>(null);
  const timers = useRef<{ ring?: ReturnType<typeof setTimeout>; dismiss?: ReturnType<typeof setTimeout> }>({});
  const set = useCallback((next: CallState | ((s: CallState) => CallState)) => {
    setSt((prev) => {
      const v = typeof next === 'function' ? next(prev) : next;
      cur.current = v;
      return v;
    });
  }, []);
  const live = (s: CallState) => s.phase !== 'idle' && s.phase !== 'ended';

  const settle = useCallback(
    (outcome: Outcome | null) => {
      clearTimeout(timers.current.ring);
      void closeMedia(media.current);
      media.current = null;
      if (!outcome) return set(IDLE);
      set((s) => ({ ...s, phase: 'ended', outcome }));
      clearTimeout(timers.current.dismiss);
      if (outcome !== 'failed' && outcome !== 'micDenied') timers.current.dismiss = setTimeout(() => set((s) => (s.phase === 'ended' ? IDLE : s)), 1800);
    },
    [set],
  );

  const post = (path: string, body: object = {}) => api<CallOut>(path, { body }).catch(() => null);

  const fail = useCallback(
    async (reason: string, outcome: Outcome = 'failed') => {
      const id = cur.current.id;
      settle(outcome);
      if (id) await post(`/calls/${id}/fail`, { reason });
    },
    [settle],
  );

  const end = useCallback(async () => {
    const s = cur.current;
    if (!s.id || !live(s)) return;
    settle(s.phase === 'outgoing' ? 'noAnswer' : 'ended');
    await post(`/calls/${s.id}/end`);
  }, [settle]);

  const join = useCallback(
    async (j: Join) => {
      try {
        media.current = await connectMedia(
          j,
          () => cur.current.phase === 'active' && void end(),
          () => live(cur.current) && void fail('connect_lost'),
        );
      } catch (e) {
        const denied = e instanceof DOMException && (e.name === 'NotAllowedError' || e.name === 'SecurityError');
        await fail(denied ? 'mic_denied' : 'connect_failed', denied ? 'micDenied' : 'failed');
      }
    },
    [end, fail],
  );

  const start = useCallback(
    async ({ orderId, to, name, phone, native }: StartCall) => {
      if (live(cur.current)) return;
      const inApp = !native && enabled;
      let r: CallOut;
      try {
        r = await api<CallOut>('/calls', { body: { orderId, to, mode: inApp ? 'in_app' : 'native' } });
      } catch (e) {
        if (!inApp && phone && !(e instanceof ApiError && e.status < 500)) return dial(phone);
        toast.error(e instanceof ApiError ? e.message : 'Couldn’t start the call');
        return;
      }
      const tel = r.tel ?? r.other?.phone ?? phone;
      if (r.mode !== 'in_app' || !r.join) return dial(tel);
      set({ phase: 'outgoing', id: r.id, orderId, orderNumber: r.orderNumber, otherRole: r.other.role, otherName: r.other.name || name, phone: tel });
      clearTimeout(timers.current.ring);
      timers.current.ring = setTimeout(() => cur.current.phase === 'outgoing' && void end(), (ringSeconds + 2) * 1000);
      await join(r.join);
    },
    [enabled, end, join, ringSeconds, set],
  );

  const accept = useCallback(async () => {
    const s = cur.current;
    if (!s.id || s.phase !== 'incoming') return;
    clearTimeout(timers.current.ring);
    set((x) => ({ ...x, phase: 'connecting' }));
    let r: CallOut;
    try {
      r = await api<CallOut>(`/calls/${s.id}/accept`, { body: {} });
    } catch {
      return settle('missed');
    }
    set((x) => ({ ...x, orderId: r.orderId, orderNumber: r.orderNumber, otherName: r.other.name || x.otherName, phone: r.other.phone }));
    if (!r.join) return fail('no_token');
    await join(r.join);
    if (cur.current.phase === 'connecting') set((x) => ({ ...x, phase: 'active', acceptedAt: Date.now() }));
  }, [fail, join, set, settle]);

  const decline = useCallback(async () => {
    const id = cur.current.id;
    settle(null);
    if (id) await post(`/calls/${id}/decline`);
  }, [settle]);

  const fallback = useCallback(async () => {
    const s = cur.current;
    if (live(s) && s.id) {
      settle(null);
      await post(`/calls/${s.id}/fail`, { reason: 'fallback' });
    } else set(IDLE);
    dial(s.phone);
  }, [set, settle]);

  const toggleMute = useCallback(() => {
    const m = !cur.current.muted;
    set((x) => ({ ...x, muted: m }));
    void media.current?.room.localParticipant.setMicrophoneEnabled(!m).catch(() => {});
  }, [set]);

  // ---------------------------------------------------------------- signalling
  const onEvent = useCallback(
    (e: RealtimeEvent) => {
      if (!e.type.startsWith('call.')) return;
      const id = String(e.callId ?? '');
      const s = cur.current;
      if (e.type === 'call.ringing') {
        const from = (e.from ?? {}) as { role?: Party; name?: string };
        if (e.to === 'staff' && from.role !== 'staff' && !live(s) && id !== s.id) {
          clearTimeout(timers.current.dismiss);
          set({ phase: 'incoming', id, orderId: String(e.orderId ?? ''), orderNumber: String(e.orderNumber ?? ''), otherRole: from.role ?? 'customer', otherName: from.name ?? '' });
          clearTimeout(timers.current.ring);
          timers.current.ring = setTimeout(() => cur.current.phase === 'incoming' && settle('missed'), (ringSeconds + 5) * 1000);
        } else if (id === s.id && s.phase === 'outgoing') set((x) => ({ ...x, ringing: true }));
        return;
      }
      if (!id || id !== s.id) return;
      if (e.type === 'call.accepted') {
        if (s.phase === 'outgoing') {
          clearTimeout(timers.current.ring);
          set((x) => ({ ...x, phase: 'active', acceptedAt: Date.now() }));
        } else if (s.phase === 'incoming') settle(null); // a colleague answered it
      } else if (e.type === 'call.declined') settle('declined');
      else if (e.type === 'call.missed') settle(s.phase === 'incoming' ? null : 'noAnswer');
      else if (e.type === 'call.ended' && live(s)) settle('ended');
    },
    [ringSeconds, set, settle],
  );
  useRealtime(['dispatch'], onEvent);

  useEffect(() => {
    const t = timers.current;
    return () => {
      clearTimeout(t.ring);
      clearTimeout(t.dismiss);
      void closeMedia(media.current);
    };
  }, []);

  return (
    <Ctx.Provider value={{ enabled, busy: live(st), start }}>
      {children}
      <CallPanel st={st} onAccept={accept} onDecline={decline} onEnd={end} onMute={toggleMute} onFallback={fallback} onClose={() => set(IDLE)} />
    </Ctx.Provider>
  );
}

/* ------------------------------------------------------------------ panel */
function CallPanel({ st, onAccept, onDecline, onEnd, onMute, onFallback, onClose }: { st: CallState; onAccept: () => void; onDecline: () => void; onEnd: () => void; onMute: () => void; onFallback: () => void; onClose: () => void }) {
  const reduce = useReducedMotion();
  const ringing = st.phase === 'outgoing' || st.phase === 'incoming';
  const failed = st.phase === 'ended' && (st.outcome === 'failed' || st.outcome === 'micDenied');
  const name = st.otherName || ROLE_LABEL[st.otherRole];
  return (
    <AnimatePresence>
      {st.phase !== 'idle' && (
        <motion.section
          key="call"
          role="dialog"
          aria-label={st.phase === 'incoming' ? `Incoming call from ${name}` : `Call with ${name}`}
          data-testid="call-panel"
          initial={reduce ? { opacity: 0 } : { opacity: 0, y: 16, scale: 0.98 }}
          animate={{ opacity: 1, y: 0, scale: 1 }}
          exit={reduce ? { opacity: 0 } : { opacity: 0, y: 12 }}
          transition={{ duration: 0.22, ease: [0.2, 0.8, 0.2, 1] }}
          className="fixed bottom-5 right-5 z-[70] w-[340px] overflow-hidden rounded-lg border border-hairline bg-surface shadow-floating"
        >
          <div className="flex items-center justify-between border-b border-hairline px-4 py-2.5">
            <span className="inline-flex items-center gap-1.5 text-[12px] font-semibold text-muted">
              {st.phase === 'incoming' ? <PhoneIncoming className="size-3.5" strokeWidth={1.5} /> : <Phone className="size-3.5" strokeWidth={1.5} />}
              {st.orderNumber ? `Order ${st.orderNumber}` : 'Call'}
            </span>
            {st.phase === 'ended' && <Button variant="ghost" size="icon-sm" aria-label="Close" onClick={onClose} icon={<X strokeWidth={1.5} />} />}
          </div>
          <div className="flex flex-col items-center px-5 pb-5 pt-6">
            <Pulse active={ringing && !reduce} still={ringing && !!reduce}>
              {st.otherRole === 'staff' ? (
                <span className="flex size-16 items-center justify-center rounded-full border-2 border-accent bg-ink"><BrandMark className="size-7 text-accent" /></span>
              ) : (
                <span className="flex size-16 items-center justify-center rounded-full bg-ink font-display text-2xl text-on-ink">{name.slice(0, 1)}</span>
              )}
            </Pulse>
            <div className="mt-3 max-w-full truncate font-display text-xl leading-7" data-testid="call-name">{name}</div>
            <span className={cn('mt-1.5 inline-flex items-center gap-1 rounded-full border px-2.5 py-0.5 text-[11px] font-semibold', ROLE_TONE[st.otherRole])} data-role={st.otherRole}>
              {st.otherRole === 'staff' && <BrandMark className="size-3" />}
              {ROLE_LABEL[st.otherRole]}
            </span>
            <Status st={st} />
            {st.phase === 'incoming' ? (
              <div className="mt-5 grid w-full grid-cols-2 gap-2">
                <Button variant="danger" onClick={onDecline} icon={<PhoneOff strokeWidth={1.5} />}>Decline</Button>
                <Button className="bg-success text-white hover:bg-success/90" onClick={onAccept} icon={<Phone strokeWidth={1.5} />} data-testid="call-accept">Accept</Button>
              </div>
            ) : failed ? (
              <div className="mt-5 grid w-full gap-2">
                {st.phone && <Button onClick={onFallback} icon={<Smartphone strokeWidth={1.5} />}>Use a phone call instead</Button>}
                <Button variant="secondary" onClick={onClose}>Close</Button>
              </div>
            ) : st.phase !== 'ended' ? (
              <>
                <div className="mt-5 flex items-center justify-center gap-3">
                  <Button variant={st.muted ? 'primary' : 'secondary'} size="icon" aria-pressed={!!st.muted} aria-label={st.muted ? 'Unmute' : 'Mute'} onClick={onMute} icon={st.muted ? <MicOff strokeWidth={1.5} /> : <Mic strokeWidth={1.5} />} />
                  <Button variant="danger" onClick={onEnd} icon={<PhoneOff strokeWidth={1.5} />} data-testid="call-end">End</Button>
                </div>
                {st.phone && (
                  <button type="button" onClick={onFallback} className="mt-3 inline-flex items-center gap-1 text-[12.5px] font-semibold text-muted underline decoration-hairline underline-offset-2 hover:text-ink">
                    <Smartphone className="size-3.5" strokeWidth={1.5} /> Phone call
                  </button>
                )}
              </>
            ) : null}
          </div>
        </motion.section>
      )}
    </AnimatePresence>
  );
}

function Status({ st }: { st: CallState }) {
  const now = useNow(1000);
  let text = '';
  if (st.phase === 'outgoing') text = st.ringing ? 'Ringing…' : 'Calling…';
  else if (st.phase === 'incoming') text = 'Incoming call';
  else if (st.phase === 'connecting') text = 'Connecting…';
  else if (st.phase === 'active') {
    const s = Math.max(0, Math.floor((now - (st.acceptedAt ?? now)) / 1000));
    text = `${String(Math.floor(s / 60)).padStart(2, '0')}:${String(s % 60).padStart(2, '0')}`;
  } else if (st.phase === 'ended' && st.outcome) text = OUTCOME[st.outcome];
  const bad = st.outcome === 'failed' || st.outcome === 'micDenied';
  return (
    <p aria-live="polite" data-testid="call-status" className={cn('mt-3 text-[14px] tabular', st.phase === 'active' ? 'font-semibold text-ink' : bad ? 'text-danger' : 'text-muted')}>
      {text}
    </p>
  );
}

/** Gold rings pulsing out from the avatar while a call rings (two still rings under Reduce Motion). */
function Pulse({ active, still, children }: { active: boolean; still: boolean; children: ReactNode }) {
  return (
    <span className="relative inline-flex size-28 items-center justify-center">
      {still && [0.62, 0.92].map((s, i) => <span key={i} aria-hidden className="absolute inset-0 rounded-full border border-accent" style={{ transform: `scale(${s})`, opacity: 0.35 - i * 0.15 }} />)}
      {active &&
        [0, 1, 2].map((i) => (
          <motion.span
            key={i}
            aria-hidden
            className="absolute inset-0 rounded-full border border-accent"
            initial={{ scale: 0.55, opacity: 0.55 }}
            animate={{ scale: 1, opacity: 0 }}
            transition={{ duration: 2.2, ease: 'easeOut', repeat: Infinity, delay: (i * 2.2) / 3 }}
          />
        ))}
      {children}
    </span>
  );
}

/** "Call in app" + "Phone call" for a party of an order; with in-app calls off, only the phone call. */
export function CallButtons({ orderId, to, name, phone, size = 'sm' }: { orderId: string; to: Party; name: string; phone?: string | null; size?: 'sm' | 'md' }) {
  const { enabled, busy, start } = useCalls();
  return (
    <div className="flex flex-wrap items-center gap-2">
      {enabled && (
        <Button variant="premium" size={size} disabled={busy} onClick={() => void start({ orderId, to, name, phone })} icon={<Phone strokeWidth={1.5} />} data-testid={`call-in-app-${to}`}>
          Call in app
        </Button>
      )}
      {(phone || !enabled) && (
        <Button variant={enabled ? 'secondary' : 'primary'} size={size} disabled={busy} onClick={() => void start({ orderId, to, name, phone, native: true })} icon={<Smartphone strokeWidth={1.5} />} data-testid={`call-phone-${to}`}>
          Phone call
        </Button>
      )}
    </div>
  );
}
