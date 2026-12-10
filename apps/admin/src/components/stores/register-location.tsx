'use client';

import { useEffect, useRef, useState } from 'react';
import { Crosshair, LocateFixed, ShieldAlert } from 'lucide-react';
import { Button } from '@/components/ui/button';
import { cn } from '@/lib/cn';
import type { LatLng } from '@/lib/geo';

/** Good enough to register a shop: the button turns green at this accuracy or better. */
export const GOOD_ACCURACY_M = 25;

export interface GpsFix extends LatLng {
  accuracy: number;
}

type State = { kind: 'idle' } | { kind: 'watching'; fix: GpsFix | null } | { kind: 'error'; message: string } | { kind: 'insecure' };

/**
 * "Register this location" — for an admin standing in the shop with a phone or laptop. Watches the browser's GPS at
 * high accuracy and shows the live fix and its accuracy (the parent draws the ring on the map). "Use this location"
 * turns green at ≤ 25 m. Browsers only share GPS over HTTPS, so plain HTTP gets a clear message instead.
 */
export function RegisterLocation({ onFix, onUse, used }: { onFix: (f: GpsFix | null) => void; onUse: (f: GpsFix) => void; used: boolean }) {
  const [st, setSt] = useState<State>({ kind: 'idle' });
  const watch = useRef<number | null>(null);
  const fixCb = useRef(onFix);
  useEffect(() => {
    fixCb.current = onFix;
  }, [onFix]);

  const stop = () => {
    if (watch.current != null) navigator.geolocation.clearWatch(watch.current);
    watch.current = null;
  };
  useEffect(() => stop, []);

  const start = () => {
    if (!window.isSecureContext) return setSt({ kind: 'insecure' });
    if (!('geolocation' in navigator)) return setSt({ kind: 'error', message: 'This browser cannot share its location. Drop the pin on the map instead.' });
    stop();
    setSt({ kind: 'watching', fix: null });
    watch.current = navigator.geolocation.watchPosition(
      (p) => {
        const fix = { lat: p.coords.latitude, lng: p.coords.longitude, accuracy: Math.round(p.coords.accuracy * 10) / 10 };
        // Keep the best fix seen: GPS often wobbles back out after settling.
        setSt((s) => (s.kind === 'watching' && s.fix && s.fix.accuracy < fix.accuracy - 5 ? s : { kind: 'watching', fix }));
      },
      (e) => {
        stop();
        setSt({ kind: 'error', message: e.code === e.PERMISSION_DENIED ? 'Location is blocked for this site. Allow it in the browser’s site settings (the icon left of the address), then try again.' : e.code === e.TIMEOUT ? 'No GPS fix yet. Step outside or near a window and try again.' : 'Your device could not find its location. Try again, or drop the pin on the map.' });
      },
      { enableHighAccuracy: true, maximumAge: 0, timeout: 30_000 },
    );
  };

  const fix = st.kind === 'watching' ? st.fix : null;
  useEffect(() => fixCb.current(fix), [fix]);
  const good = !!fix && fix.accuracy <= GOOD_ACCURACY_M;

  if (st.kind === 'insecure')
    return (
      <Box tone="warning" icon={<ShieldAlert className="size-4" strokeWidth={1.75} />}>
        Browsers share GPS only on a secure page. Open the admin at <b>https://</b> (not http://) on this device, or drop the pin on the map.
      </Box>
    );
  if (st.kind === 'error')
    return (
      <Box tone="warning" icon={<ShieldAlert className="size-4" strokeWidth={1.75} />}>
        <span className="flex-1">{st.message}</span>
        <Button size="sm" variant="secondary" onClick={start}>Try again</Button>
      </Box>
    );
  if (st.kind === 'idle')
    return used ? (
      <div className="flex items-center gap-3 rounded-md bg-success-soft p-3 text-[13px]">
        <LocateFixed className="size-4 shrink-0 text-success" strokeWidth={1.75} />
        <span className="flex-1">Registered from this device’s GPS. Drag the gold pin on the map to fine-tune it.</span>
        <Button size="sm" variant="secondary" onClick={start}>Register again</Button>
      </div>
    ) : (
      <div className="flex flex-col gap-2 rounded-md border border-dashed border-ink/20 p-3">
        <p className="text-[13px] text-muted">Standing in the shop? Use this device’s GPS to save the exact spot where riders collect orders.</p>
        <Button icon={<LocateFixed strokeWidth={1.5} />} onClick={start} className="self-start">Register this location</Button>
      </div>
    );
  return (
    <div className="flex flex-col gap-2 rounded-md border border-hairline p-3" aria-live="polite">
      <div className="flex items-center gap-2 text-[13px]">
        <span className={cn('relative flex size-2.5', !good && 'animate-pulse')}>
          <span className={cn('absolute inset-0 rounded-full', good ? 'bg-success' : 'bg-warning')} />
        </span>
        {fix ? (
          <span>
            Accuracy <b className="tabular">±{Math.round(fix.accuracy)} m</b>
            <span className="text-muted">{good ? ' — good enough to register' : ` — waiting for ±${GOOD_ACCURACY_M} m or better`}</span>
          </span>
        ) : (
          <span className="text-muted">Finding your position…</span>
        )}
      </div>
      <div className="flex flex-wrap items-center gap-2">
        <button
          type="button"
          disabled={!fix}
          onClick={() => {
            if (!fix) return;
            onUse(fix);
            stop();
            setSt({ kind: 'idle' });
          }}
          className={cn(
            'inline-flex h-10 items-center gap-2 rounded-sm px-4 text-sm font-semibold transition-colors duration-300 disabled:opacity-40',
            good ? 'bg-success text-white hover:bg-success/90' : 'border border-ink/18 bg-surface text-ink hover:border-ink/40',
          )}
        >
          <Crosshair className="size-4" strokeWidth={1.75} /> {good ? 'Use this location' : fix ? `Use anyway (±${Math.round(fix.accuracy)} m)` : 'Use this location'}
        </button>
        <Button
          variant="ghost"
          size="sm"
          onClick={() => {
            stop();
            setSt({ kind: 'idle' });
          }}
        >
          Cancel
        </Button>
      </div>
    </div>
  );
}

function Box({ tone, icon, children }: { tone: 'warning'; icon: React.ReactNode; children: React.ReactNode }) {
  return <div className={cn('flex items-start gap-2 rounded-md p-3 text-[13px]', tone === 'warning' && 'bg-warning-soft text-ink')}>{icon}{children}</div>;
}
