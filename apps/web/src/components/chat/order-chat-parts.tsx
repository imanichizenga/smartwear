'use client';

import { rojWeb } from '@smartwear/brand';
import { Ic, Icon } from '@/components/ui/icons';
import type { useT } from '@/lib/hooks';
import { obj, str, type Json } from '@/lib/json';

/**
 * Milestone 6 — the 3-party order chat pieces on the web, matching the apps and the admin: each party has a
 * coloured name label (customer = ink, rider = the map's rider blue, Room Of Jeans = gold with the mark), trip
 * events are centred lines, a shared location is a pin card.
 */
type T = ReturnType<typeof useT>;
export type Role = 'customer' | 'rider' | 'staff';

const ROLE_COLOR: Record<Role, string> = { customer: 'var(--sw-ink)', rider: 'var(--sw-map-rider)', staff: 'var(--sw-accent)' };
const ROLE_KEY: Record<Role, string> = { customer: 'chat.role.customer', rider: 'chat.role.rider', staff: 'chat.role.staff' };

export function roleName(t: T, r: Role) {
  return t(ROLE_KEY[r]);
}

function Mark() {
  return <img src={rojWeb.mark(64)} alt="" width={12} height={12} className="inline-block size-3" />;
}

export function RoleLabel({ t, role, name }: { t: T; role: Role; name: string }) {
  return (
    <span className="inline-flex items-center gap-1 text-[11.5px]" data-role={role} aria-label={`${name}, ${roleName(t, role)}`}>
      {role === 'staff' && <Mark />}
      <span className="font-semibold" style={{ color: ROLE_COLOR[role] }}>{name}</span>
      <span className="text-muted">· {roleName(t, role)}</span>
    </span>
  );
}

export function eventText(t: T, m: Json) {
  const d = obj(m, 'data') ?? {};
  const rider = str(d, 'rider') || t('chat.event.yourRider');
  switch (str(d, 'event')) {
    case 'assigned':
      return t('chat.event.assigned', { rider });
    case 'started':
      return t('chat.event.started', { rider });
    case 'arrived':
      return t('chat.event.arrived', { rider });
    case 'delivered':
      return t('chat.event.delivered');
    case 'cancelled':
      return t('chat.event.cancelled');
    case 'joined':
      return t('chat.event.joined', { name: str(d, 'staff') });
    default:
      return str(m, 'body');
  }
}

export function EventLine({ t, m }: { t: T; m: Json }) {
  const at = new Date(str(m, 'at'));
  const ev = str(obj(m, 'data') ?? {}, 'event');
  return (
    <div className="my-2 flex justify-center" data-event={ev}>
      <span className="t-caption inline-flex items-center gap-1.5 rounded-full border border-hairline bg-surface px-3 py-1 text-muted">
        {ev === 'joined' && <Mark />}
        {eventText(t, m)}
        <span className="text-[10.5px] text-subtle" suppressHydrationWarning>{`${String(at.getHours()).padStart(2, '0')}:${String(at.getMinutes()).padStart(2, '0')}`}</span>
      </span>
    </div>
  );
}

export function LocationCard({ t, d, mine }: { t: T; d: Json; mine: boolean }) {
  const lat = Number(d.lat);
  const lng = Number(d.lng);
  const label = str(d, 'label') || t('chat.location');
  return (
    <a
      href={`https://www.google.com/maps/search/?api=1&query=${lat},${lng}`}
      target="_blank"
      rel="noreferrer"
      className="flex max-w-full items-center gap-3"
      data-testid="location-card"
      aria-label={`${label}, ${t('chat.location.open')}`}
    >
      <span className="flex size-9 shrink-0 items-center justify-center rounded-full" style={{ background: mine ? 'color-mix(in srgb, var(--sw-on-ink) 14%, transparent)' : 'var(--sw-ink)', color: 'var(--sw-on-ink)' }}>
        <Icon icon={Ic.mapPin} size={18} />
      </span>
      <span className="min-w-0 flex-1">
        <span className="t-body-m block truncate font-semibold" style={{ color: 'inherit' }}>{label}</span>
        <span className="t-caption block tabular-nums" style={{ color: mine ? 'color-mix(in srgb, var(--sw-on-ink) 70%, transparent)' : 'var(--sw-muted)' }}>
          {lat.toFixed(5)}, {lng.toFixed(5)}
        </span>
      </span>
      <Icon icon={Ic.externalLink} size={14} className="opacity-60" />
    </a>
  );
}

export const CUSTOMER_QUICK = ['chat.quick.comingDown', 'chat.quick.gateBlue', 'chat.quick.callMe'];

export function QuickBar({ t, keys, onPick, onShareLocation, locating }: { t: T; keys: string[]; onPick: (text: string) => void; onShareLocation: () => void; locating: boolean }) {
  return (
    <div className="scrollbar-none flex shrink-0 gap-2 overflow-x-auto border-t border-hairline bg-surface px-3 pt-2" role="group" aria-label={t('chat.quick.label')}>
      <button type="button" disabled={locating} onClick={onShareLocation} data-testid="chat-share-location" className="t-caption inline-flex h-9 shrink-0 items-center gap-1.5 rounded-full border border-hairline px-3 font-semibold text-ink hover:border-ink/40 disabled:opacity-60">
        <Icon icon={Ic.mapPin} size={15} />
        {t('chat.shareLocation')}
      </button>
      {keys.map((k) => (
        <button key={k} type="button" onClick={() => onPick(t(k))} className="t-caption inline-flex h-9 shrink-0 items-center rounded-full border border-hairline px-3 text-muted hover:border-ink/40 hover:text-ink">
          {t(k)}
        </button>
      ))}
    </div>
  );
}

/** Roles (other than me) that have read a message sent at `at`. */
export function readers(thread: Json | null, at: number, me: Role): Role[] {
  const rb = thread ? obj(thread, 'readBy') : null;
  if (!rb) return [];
  return (['customer', 'rider', 'staff'] as Role[]).filter((r) => r !== me && str(rb, r) && Date.parse(str(rb, r)) >= at);
}

/** The browser's position for "Share my location" (8 s, high accuracy), or null. */
export function browserLocation(): Promise<{ lat: number; lng: number } | null> {
  return new Promise((resolve) => {
    if (typeof navigator === 'undefined' || !navigator.geolocation) return resolve(null);
    navigator.geolocation.getCurrentPosition(
      (p) => resolve({ lat: p.coords.latitude, lng: p.coords.longitude }),
      () => resolve(null),
      { enableHighAccuracy: true, timeout: 8000, maximumAge: 30000 },
    );
  });
}
