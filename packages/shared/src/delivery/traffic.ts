/**
 * Maps §4 — traffic on a route. The API sends Google's speed reading intervals as polyline point ranges
 * `[{from, to, speed}]` (NORMAL | SLOW | TRAFFIC_JAM), covering the polyline without overlap. Maps draw the route in
 * ink as usual, then these segments on top: amber for slow, deep red for a jam. Dart twin:
 * packages/roj_flutter/lib/core/traffic.dart.
 */
export type TrafficSpeed = 'NORMAL' | 'SLOW' | 'TRAFFIC_JAM';
export interface TrafficInterval {
  from: number;
  to: number;
  speed: TrafficSpeed | string;
}
export interface TrafficSegment<P> {
  speed: 'SLOW' | 'TRAFFIC_JAM';
  points: P[];
}

/** The slow and jammed stretches of `points` (consecutive equal-speed intervals merged). Out-of-range or empty
 *  intervals are ignored, so a stale traffic list against a newer polyline can never throw. */
export function trafficSegments<P>(points: readonly P[], intervals: readonly TrafficInterval[] | null | undefined): TrafficSegment<P>[] {
  const out: TrafficSegment<P>[] = [];
  const last = points.length - 1;
  for (const iv of intervals ?? []) {
    if (iv.speed !== 'SLOW' && iv.speed !== 'TRAFFIC_JAM') continue;
    const a = Math.max(0, Math.min(last, Math.floor(iv.from)));
    const b = Math.max(0, Math.min(last, Math.floor(iv.to)));
    if (b <= a) continue;
    const prev = out[out.length - 1];
    const slice = points.slice(a, b + 1);
    if (prev && prev.speed === iv.speed && prev.points[prev.points.length - 1] === points[a]) prev.points.push(...slice.slice(1));
    else out.push({ speed: iv.speed, points: slice });
  }
  return out;
}

/** "+6 min traffic" — the delay worth mentioning (≥ 2 min), in whole minutes; null otherwise. */
export function trafficDelayMinutes(delaySeconds: number | null | undefined): number | null {
  if (!delaySeconds || delaySeconds < 120) return null;
  return Math.round(delaySeconds / 60);
}
