'use client';

import { useEffect, useSyncExternalStore, type ReactNode } from 'react';
import { BrandLogo } from '@/components/brand/logo';
import { SwButton } from '@/components/ui/button';
import { cn } from '@/components/ui/cn';
import { Icon, Ic } from '@/components/ui/icons';
import { openSheet, toast } from '@/components/ui/overlay';
import { api, ApiException, errorMessage } from '@/lib/api';
import { useConfig, useT } from '@/lib/hooks';
import type { Json } from '@/lib/json';
import { realtime, type RtEvent } from '@/lib/realtime';

/**
 * Milestone 7 — in-app calls on the customer web (order tracking). Same flow as the apps: `POST /v1/calls` returns a
 * LiveKit join token (or, with calls disabled / "Phone call", a `tel` number and the call is logged); signalling on
 * the socket the session already holds (`user.<id>` is joined by the server). A floating panel shows the call; the
 * rider can ring the customer here too.
 */

type Party = 'customer' | 'rider' | 'staff';
type Phase = 'idle' | 'outgoing' | 'incoming' | 'connecting' | 'active' | 'ended';
type Outcome = 'ended' | 'declined' | 'noAnswer' | 'missed' | 'failed' | 'micDenied';
interface State {
  phase: Phase;
  id?: string;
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

const IDLE: State = { phase: 'idle', otherRole: 'rider', otherName: '' };
let st: State = IDLE;
const subs = new Set<() => void>();
const set = (next: State | ((s: State) => State)) => {
  st = typeof next === 'function' ? next(st) : next;
  subs.forEach((f) => f());
};
const live = (s: State) => s.phase !== 'idle' && s.phase !== 'ended';

let room: import('livekit-client').Room | null = null;
let audio: HTMLMediaElement[] = [];
let ringTimer: ReturnType<typeof setTimeout> | undefined;
let dismissTimer: ReturnType<typeof setTimeout> | undefined;
let ringSeconds = 30;

const dial = (phone?: string | null) => {
  if (phone) window.location.href = `tel:${phone}`;
};
const quiet = (p: Promise<unknown>) => p.catch(() => {});

async function hangUp() {
  const r = room;
  room = null;
  audio.forEach((el) => el.remove());
  audio = [];
  if (r) await r.disconnect().catch(() => {});
}

function settle(outcome: Outcome | null) {
  clearTimeout(ringTimer);
  void hangUp();
  if (!outcome) return set(IDLE);
  set((s) => ({ ...s, phase: 'ended', outcome }));
  clearTimeout(dismissTimer);
  if (outcome !== 'failed' && outcome !== 'micDenied') dismissTimer = setTimeout(() => st.phase === 'ended' && set(IDLE), 1800);
}

async function fail(reason: string, outcome: Outcome = 'failed') {
  const id = st.id;
  settle(outcome);
  if (id) await quiet(api.post(`/calls/${id}/fail`, { reason }));
}

async function end() {
  if (!st.id || !live(st)) return;
  const id = st.id;
  settle(st.phase === 'outgoing' ? 'noAnswer' : 'ended');
  await quiet(api.post(`/calls/${id}/end`));
}

async function join(j: Join) {
  try {
    const lk = await import('livekit-client');
    const r = new lk.Room({ adaptiveStream: false, dynacast: false });
    room = r;
    r.on(lk.RoomEvent.TrackSubscribed, (track) => {
      if (track.kind !== lk.Track.Kind.Audio) return;
      const el = track.attach();
      document.body.appendChild(el);
      audio.push(el);
    })
      .on(lk.RoomEvent.ParticipantDisconnected, () => r.remoteParticipants.size === 0 && st.phase === 'active' && void end())
      .on(lk.RoomEvent.Disconnected, (why) => why !== lk.DisconnectReason.CLIENT_INITIATED && live(st) && void fail('connect_lost'));
    await r.connect(j.url, j.token);
    await r.localParticipant.setMicrophoneEnabled(true);
  } catch (e) {
    const denied = e instanceof DOMException && (e.name === 'NotAllowedError' || e.name === 'SecurityError');
    await fail(denied ? 'mic_denied' : 'connect_failed', denied ? 'micDenied' : 'failed');
  }
}

/** Starts a call about an order. In-app when [enabled] and not [native]; otherwise the dialer (logged). */
export async function startCall({ orderId, to, name, phone, native, enabled }: { orderId: string; to: Party; name: string; phone?: string | null; native?: boolean; enabled: boolean }) {
  if (live(st)) return;
  const inApp = !native && enabled;
  let r: Json;
  try {
    r = await api.post<Json>('/calls', { orderId, to, mode: inApp ? 'in_app' : 'native' });
  } catch (e) {
    if (!inApp && phone && e instanceof ApiException && (e.isNetwork || e.status >= 500)) return dial(phone);
    throw e;
  }
  const other = (r.other ?? {}) as { role?: Party; name?: string; phone?: string | null };
  const tel = (r.tel as string | null | undefined) ?? other.phone ?? phone;
  const j = r.join as Join | undefined;
  if (r.mode !== 'in_app' || !j) return dial(tel);
  set({ phase: 'outgoing', id: String(r.id), orderNumber: String(r.orderNumber ?? ''), otherRole: other.role ?? to, otherName: other.name || name, phone: tel });
  clearTimeout(ringTimer);
  ringTimer = setTimeout(() => st.phase === 'outgoing' && void end(), (ringSeconds + 2) * 1000);
  await join(j);
}

async function accept() {
  if (!st.id || st.phase !== 'incoming') return;
  const id = st.id;
  clearTimeout(ringTimer);
  set((s) => ({ ...s, phase: 'connecting' }));
  let r: Json;
  try {
    r = await api.post<Json>(`/calls/${id}/accept`);
  } catch {
    return settle('missed');
  }
  const other = (r.other ?? {}) as { name?: string; phone?: string | null };
  set((s) => ({ ...s, orderNumber: String(r.orderNumber ?? s.orderNumber ?? ''), otherName: other.name || s.otherName, phone: other.phone }));
  const j = r.join as Join | undefined;
  if (!j) return fail('no_token');
  await join(j);
  if ((st as State).phase === 'connecting') set((s) => ({ ...s, phase: 'active', acceptedAt: Date.now() }));
}

async function decline() {
  const id = st.id;
  settle(null);
  if (id) await quiet(api.post(`/calls/${id}/decline`));
}

async function fallback() {
  const s = st;
  if (live(s) && s.id) {
    settle(null);
    await quiet(api.post(`/calls/${s.id}/fail`, { reason: 'fallback' }));
  } else set(IDLE);
  dial(s.phone);
}

function toggleMute() {
  const m = !st.muted;
  set((s) => ({ ...s, muted: m }));
  void room?.localParticipant.setMicrophoneEnabled(!m).catch(() => {});
}

function onEvent(e: RtEvent) {
  const type = String(e.type ?? '');
  if (!type.startsWith('call.')) return;
  const id = String(e.callId ?? '');
  if (type === 'call.ringing') {
    const from = (e.from ?? {}) as { role?: Party; name?: string };
    if (e.to === 'customer' && !live(st) && id !== st.id) {
      clearTimeout(dismissTimer);
      set({ phase: 'incoming', id, orderNumber: String(e.orderNumber ?? ''), otherRole: from.role ?? 'rider', otherName: from.name ?? '' });
      clearTimeout(ringTimer);
      ringTimer = setTimeout(() => st.phase === 'incoming' && settle('missed'), (ringSeconds + 5) * 1000);
    } else if (id === st.id && st.phase === 'outgoing') set((s) => ({ ...s, ringing: true }));
    return;
  }
  if (!id || id !== st.id) return;
  if (type === 'call.accepted') {
    if (st.phase === 'outgoing') {
      clearTimeout(ringTimer);
      set((s) => ({ ...s, phase: 'active', acceptedAt: Date.now() }));
    } else if (st.phase === 'incoming') settle(null);
  } else if (type === 'call.declined') settle('declined');
  else if (type === 'call.missed') settle(st.phase === 'incoming' ? 'missed' : 'noAnswer');
  else if (type === 'call.ended' && live(st)) settle('ended');
}

/** The "Call in app / Phone call" choice (straight to the dialer when in-app calls are off). */
export async function showCallOptions(t: (k: string, v?: Record<string, string | number>) => string, o: { orderId: string; to: Party; name: string; phone?: string | null; enabled: boolean }) {
  const go = async (native: boolean) => {
    try {
      await startCall({ ...o, native });
    } catch (e) {
      toast(e instanceof ApiException && e.code === 'call_unavailable' ? t('call.unavailable') : errorMessage(e, t), { error: true });
    }
  };
  if (!o.enabled) return go(true);
  const native = await openSheet<boolean>(
    (close) => (
      <div className="px-3 pb-5 pt-1">
        <CallOption icon={Ic.phone} title={t('call.inApp')} hint={t('call.inAppHint')} gold onPress={() => close(false)} testId="call-option-app" />
        <CallOption icon={Ic.smartphone} title={t('call.phone')} hint={[o.phone, t('call.phoneHint')].filter(Boolean).join(' · ')} onPress={() => close(true)} testId="call-option-phone" />
      </div>
    ),
    { title: t('call.choose', { name: o.name }) },
  );
  if (native !== undefined) await go(native);
}

function CallOption({ icon, title, hint, gold, onPress, testId }: { icon: typeof Ic.phone; title: string; hint: string; gold?: boolean; onPress: () => void; testId: string }) {
  return (
    <button type="button" onClick={onPress} data-testid={testId} className="flex w-full items-center gap-4 rounded-md px-2 py-3 text-left hover:bg-[color-mix(in_srgb,var(--sw-ink)_4%,transparent)]">
      <span className={cn('flex size-11 shrink-0 items-center justify-center rounded-full', gold ? 'bg-accent text-on-accent' : 'border border-hairline bg-surface')}>
        <Icon icon={icon} size={20} />
      </span>
      <span className="min-w-0 flex-1">
        <span className="t-title-m block">{title}</span>
        <span className="t-caption block text-muted tabular-nums">{hint}</span>
      </span>
      <Icon icon={Ic.chevronRight} size={18} className="text-subtle" />
    </button>
  );
}

/* ------------------------------------------------------------------ panel */
const ROLE_COLOR: Record<Party, string> = { customer: 'var(--sw-ink)', rider: 'var(--sw-map-rider)', staff: 'var(--sw-accent)' };

/** In-app calls are switched on (Settings → In-app calls → LiveKit). */
export function useCallsEnabled() {
  return (useConfig().data?.calls as Json | undefined)?.provider === 'livekit';
}

export function CallHost() {
  const t = useT();
  const ringTimeoutSeconds = Number((useConfig().data?.calls as Json | undefined)?.ringTimeoutSeconds ?? 0);
  const s = useSyncExternalStore(
    (f) => {
      subs.add(f);
      return () => void subs.delete(f);
    },
    () => st,
    () => IDLE,
  );
  useEffect(() => {
    if (ringTimeoutSeconds) ringSeconds = ringTimeoutSeconds;
  }, [ringTimeoutSeconds]);
  useEffect(() => realtime.onEvent(onEvent), []);
  if (s.phase === 'idle') return null;
  const ringing = s.phase === 'outgoing' || s.phase === 'incoming';
  const failed = s.phase === 'ended' && (s.outcome === 'failed' || s.outcome === 'micDenied');
  const name = s.otherName || t(`chat.role.${s.otherRole}`);
  return (
    <section
      role="dialog"
      aria-label={s.phase === 'incoming' ? `${t('call.incoming')} · ${name}` : name}
      data-testid="call-panel"
      className="sw-fade-in fixed inset-x-3 bottom-3 z-[80] mx-auto max-w-[360px] overflow-hidden rounded-lg border border-hairline bg-surface md:inset-x-auto md:bottom-6 md:right-6"
      style={{ boxShadow: 'var(--sw-shadow-floating, 0 18px 48px rgba(20,17,15,0.18))' }}
    >
      {s.orderNumber && <div className="t-caption border-b border-hairline px-4 py-2.5 text-muted tabular-nums">{t('call.about', { number: s.orderNumber })}</div>}
      <div className="flex flex-col items-center px-5 pb-5 pt-6">
        <Rings active={ringing}>
          {s.otherRole === 'staff' ? (
            <span className="flex size-16 items-center justify-center rounded-full border-2 border-accent bg-ink"><BrandLogo size={30} /></span>
          ) : (
            <span className="t-display-s flex size-16 items-center justify-center rounded-full bg-blush">{name.slice(0, 1)}</span>
          )}
        </Rings>
        <div className="t-display-s mt-3 max-w-full truncate" data-testid="call-name">{name}</div>
        <span className="t-label-s mt-1.5 rounded-full border px-2.5 py-0.5 font-semibold" data-role={s.otherRole} style={{ color: ROLE_COLOR[s.otherRole], borderColor: `color-mix(in srgb, ${ROLE_COLOR[s.otherRole]} 35%, transparent)`, background: `color-mix(in srgb, ${ROLE_COLOR[s.otherRole]} 10%, transparent)` }}>
          {t(`chat.role.${s.otherRole}`)}
        </span>
        <Status s={s} />
        {s.phase === 'incoming' ? (
          <div className="mt-5 flex w-full justify-evenly">
            <Round icon={Ic.phone} label={t('call.decline')} danger rotate onPress={() => void decline()} />
            <Round icon={Ic.phone} label={t('call.accept')} success onPress={() => void accept()} testId="call-accept" />
          </div>
        ) : failed ? (
          <div className="mt-5 grid w-full gap-2">
            {s.phone && <SwButton label={t('call.fallback')} icon={Ic.smartphone} expand onPress={() => void fallback()} />}
            <SwButton label={t('call.close')} variant="secondary" expand onPress={() => set(IDLE)} />
          </div>
        ) : s.phase !== 'ended' ? (
          <>
            <div className="mt-5 flex w-full justify-evenly">
              <Round icon={Ic.mic} label={t(s.muted ? 'call.unmute' : 'call.mute')} pressed={!!s.muted} onPress={toggleMute} />
              <Round icon={Ic.phone} label={t('call.end')} danger rotate onPress={() => void end()} testId="call-end" />
            </div>
            {s.phone && (
              <button type="button" onClick={() => void fallback()} className="t-label mt-3 inline-flex items-center gap-1.5 text-muted underline decoration-hairline underline-offset-2">
                <Icon icon={Ic.smartphone} size={16} /> {t('call.phone')}
              </button>
            )}
          </>
        ) : null}
      </div>
    </section>
  );
}

function Status({ s }: { s: State }) {
  const t = useT();
  const now = useTick(s.phase === 'active');
  let text = '';
  if (s.phase === 'outgoing') text = t(s.ringing ? 'call.ringing' : 'call.calling');
  else if (s.phase === 'incoming') text = t('call.incoming');
  else if (s.phase === 'connecting') text = t('call.connecting');
  else if (s.phase === 'active') {
    const sec = Math.max(0, Math.floor((now - (s.acceptedAt ?? now)) / 1000));
    text = `${String(Math.floor(sec / 60)).padStart(2, '0')}:${String(sec % 60).padStart(2, '0')}`;
  } else if (s.outcome) text = t({ ended: 'call.ended', declined: 'call.declined', noAnswer: 'call.noAnswer', missed: 'call.missed', failed: 'call.failed', micDenied: 'call.micDenied' }[s.outcome]);
  const bad = s.outcome === 'failed' || s.outcome === 'micDenied';
  return (
    <p aria-live="polite" data-testid="call-status" className={cn('t-title-m mt-3 tabular-nums', s.phase === 'active' ? 'text-ink' : bad ? 'text-danger' : 'text-muted')} style={{ fontWeight: 500 }}>
      {text}
    </p>
  );
}

/** A clock that ticks every second while [on]. */
function useTick(on: boolean) {
  const subscribe = (f: () => void) => {
    if (!on) return () => {};
    const i = setInterval(f, 1000);
    return () => clearInterval(i);
  };
  return useSyncExternalStore(subscribe, () => Math.floor(Date.now() / 1000) * 1000, () => 0);
}

function Round({ icon, label, onPress, danger, success, rotate, pressed, testId }: { icon: typeof Ic.phone; label: string; onPress: () => void; danger?: boolean; success?: boolean; rotate?: boolean; pressed?: boolean; testId?: string }) {
  return (
    <button type="button" onClick={onPress} aria-label={label} aria-pressed={pressed} data-testid={testId} className="flex flex-col items-center gap-2">
      <span
        className={cn('flex size-14 items-center justify-center rounded-full transition-colors', danger ? 'bg-danger text-white' : success ? 'bg-success text-white' : pressed ? 'bg-ink text-on-ink' : 'border border-hairline bg-surface text-ink')}
      >
        <Icon icon={icon} size={24} style={rotate ? { transform: 'rotate(135deg)' } : undefined} />
      </span>
      <span className="t-caption text-muted">{label}</span>
    </button>
  );
}

/** Gold rings pulsing out from the avatar while ringing (still rings under Reduce Motion — see globals.css). */
function Rings({ active, children }: { active: boolean; children: ReactNode }) {
  return (
    <span className="relative inline-flex size-28 items-center justify-center">
      {active && [0, 1, 2].map((i) => <span key={i} aria-hidden className="sw-call-ring absolute inset-0 rounded-full border border-accent" style={{ animationDelay: `${(i * 2.2) / 3}s` }} />)}
      {children}
    </span>
  );
}
