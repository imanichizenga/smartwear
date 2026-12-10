'use client';

import { useEffect, useMemo, useState } from 'react';
import { RouteFollower } from '@smartwear/shared';
import type { LatLng } from '@/lib/geo';

/**
 * Riders report every 3–5 s; drawing the raw points makes them jump. The shared RouteFollower moves the displayed
 * position along the rider's route (when known) over the gap between fixes, never backwards, dead-reckoning ≤ 3 s,
 * with the bearing eased the short way round — the same motion as the customer's tracking page. Reduce Motion snaps.
 */
export function useGlide(target: LatLng, heading: number | null | undefined, track?: LatLng[] | null): { pos: LatLng; heading: number | null } {
  const reduce = typeof window !== 'undefined' && window.matchMedia('(prefers-reduced-motion: reduce)').matches;
  const follower = useMemo(() => new RouteFollower(reduce), [reduce]);
  const [state, setState] = useState({ pos: target, heading: heading ?? null });
  const trackKey = track && track.length >= 2 ? `${track.length}:${track[0]!.lat},${track[0]!.lng}:${track[track.length - 1]!.lat}` : '';

  useEffect(() => {
    follower.setRoute(track ?? null, performance.now());
  }, [follower, trackKey]); // eslint-disable-line react-hooks/exhaustive-deps

  useEffect(() => {
    follower.push({ lat: target.lat, lng: target.lng, heading }, performance.now());
    let raf = 0;
    const tick = (now: number) => {
      const s = follower.state(now);
      setState({ pos: { lat: s.lat, lng: s.lng }, heading: s.heading });
      if (follower.moving(now)) raf = requestAnimationFrame(tick);
    };
    raf = requestAnimationFrame(tick);
    return () => cancelAnimationFrame(raf);
  }, [follower, target.lat, target.lng, heading]);

  return state;
}
