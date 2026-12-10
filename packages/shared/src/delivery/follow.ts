/**
 * Smooth rider motion between realtime fixes (customer tracking, rider app, admin Live Operations).
 *
 * - Each fix is projected onto the current route; the marker travels *along the route* (never straight across
 *   buildings) from where it is shown to the fix, over the gap between the last two fixes.
 * - It never moves backwards on the route: a fix behind the shown progress holds the marker (GPS wobble).
 * - When a fix is late, it keeps going at the last speed for at most 3 s (dead reckoning), then holds.
 * - Off the route (> 40 m from it) or without a route, it glides in a straight line.
 * - The bearing turns the short way round, eased.
 * Pure and clock-free (pass `now` in ms) so web, admin and tests share one implementation; the Dart twin is
 * `apps/mobile/lib/core/follow.dart`.
 */
export interface FollowPoint {
  lat: number;
  lng: number;
}
export interface FollowFix extends FollowPoint {
  heading?: number | null;
  /** m/s, if the device reported it */
  speed?: number | null;
}
export interface FollowState extends FollowPoint {
  heading: number | null;
}

const R = 6371008.8;
const rad = (d: number) => (d * Math.PI) / 180;
export const ON_ROUTE_METERS = 40;
export const DEAD_RECKON_MS = 3000;
const MIN_GLIDE_MS = 400;
const MAX_GLIDE_MS = 5000;
const DEFAULT_GLIDE_MS = 1200;

export function distanceM(a: FollowPoint, b: FollowPoint): number {
  const dLat = rad(b.lat - a.lat);
  const dLng = rad(b.lng - a.lng);
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(rad(a.lat)) * Math.cos(rad(b.lat)) * Math.sin(dLng / 2) ** 2;
  return 2 * R * Math.asin(Math.min(1, Math.sqrt(h)));
}

export function bearingDeg(a: FollowPoint, b: FollowPoint): number {
  const y = Math.sin(rad(b.lng - a.lng)) * Math.cos(rad(b.lat));
  const x = Math.cos(rad(a.lat)) * Math.sin(rad(b.lat)) - Math.sin(rad(a.lat)) * Math.cos(rad(b.lat)) * Math.cos(rad(b.lng - a.lng));
  return ((Math.atan2(y, x) * 180) / Math.PI + 360) % 360;
}

/** Shortest-way angle interpolation, 0..360. */
export function lerpAngleDeg(a: number, b: number, t: number): number {
  const d = ((((b - a) % 360) + 540) % 360) - 180;
  return (a + d * t + 360) % 360;
}

/** A polyline with cumulative distances: project a point onto it, and walk to a distance along it. */
export class RouteLine {
  readonly cum: number[];
  readonly length: number;
  constructor(readonly pts: FollowPoint[]) {
    this.cum = [0];
    for (let i = 1; i < pts.length; i++) this.cum.push(this.cum[i - 1]! + distanceM(pts[i - 1]!, pts[i]!));
    this.length = this.cum[this.cum.length - 1] ?? 0;
  }

  /** Distance along the line of the closest point to `p`, and how far `p` is from the line (local equirectangular). */
  project(p: FollowPoint): { along: number; off: number } {
    let best = { along: 0, off: Infinity };
    const kx = Math.cos(rad(p.lat)) * 111_320;
    const ky = 110_574;
    for (let i = 1; i < this.pts.length; i++) {
      const a = this.pts[i - 1]!;
      const b = this.pts[i]!;
      const ax = (a.lng - p.lng) * kx, ay = (a.lat - p.lat) * ky;
      const bx = (b.lng - p.lng) * kx, by = (b.lat - p.lat) * ky;
      const dx = bx - ax, dy = by - ay;
      const len2 = dx * dx + dy * dy;
      const t = len2 > 0 ? Math.max(0, Math.min(1, -(ax * dx + ay * dy) / len2)) : 0;
      const cx = ax + dx * t, cy = ay + dy * t;
      const off = Math.hypot(cx, cy);
      if (off < best.off) best = { along: this.cum[i - 1]! + (this.cum[i]! - this.cum[i - 1]!) * t, off };
    }
    return best;
  }

  /** The point and segment bearing at `along` metres. */
  at(along: number): FollowState {
    const s = Math.max(0, Math.min(this.length, along));
    let i = 1;
    while (i < this.cum.length - 1 && this.cum[i]! < s) i++;
    const a = this.pts[i - 1]!;
    const b = this.pts[i] ?? a;
    const seg = this.cum[i]! - this.cum[i - 1]!;
    const t = seg > 0 ? (s - this.cum[i - 1]!) / seg : 0;
    return { lat: a.lat + (b.lat - a.lat) * t, lng: a.lng + (b.lng - a.lng) * t, heading: seg > 0 ? bearingDeg(a, b) : null };
  }
}

type Leg =
  | { kind: 'route'; from: number; to: number; t0: number; ms: number; speed: number }
  | { kind: 'line'; from: FollowPoint; to: FollowPoint; t0: number; ms: number };

export class RouteFollower {
  private route: RouteLine | null = null;
  private leg: Leg | null = null;
  private lastFixAt: number | null = null;
  private gapMs = DEFAULT_GLIDE_MS;
  private shown: FollowState | null = null;
  private progress = 0;
  private fixHeading: number | null = null;

  constructor(private readonly reduceMotion = false) {}

  /** A new route (a `job.route` re-route or the next leg): motion continues from where the marker is shown. */
  setRoute(points: FollowPoint[] | null | undefined, now: number): void {
    const pos = this.shown ? this.state(now) : null;
    this.route = points && points.length >= 2 ? new RouteLine(points) : null;
    this.leg = null;
    if (pos && this.route) {
      const pr = this.route.project(pos);
      this.progress = pr.off <= ON_ROUTE_METERS ? pr.along : 0;
    }
  }

  /** A realtime fix. Returns nothing; read `state(now)` each frame. */
  push(fix: FollowFix, now: number): void {
    if (this.lastFixAt != null) this.gapMs = Math.max(MIN_GLIDE_MS, Math.min(MAX_GLIDE_MS, now - this.lastFixAt));
    this.lastFixAt = now;
    if (fix.heading != null) this.fixHeading = fix.heading;
    const cur = this.shown ? this.state(now) : null;
    if (!cur || this.reduceMotion) {
      this.leg = null;
      this.shown = { lat: fix.lat, lng: fix.lng, heading: fix.heading ?? this.fixHeading };
      if (this.route) {
        const pr = this.route.project(fix);
        if (pr.off <= ON_ROUTE_METERS) this.progress = Math.max(this.progress, pr.along);
      }
      return;
    }
    const pr = this.route?.project(fix);
    if (this.route && pr && pr.off <= ON_ROUTE_METERS) {
      const here = this.route.project(cur);
      const from = here.off <= ON_ROUTE_METERS ? Math.max(this.progress, here.along) : here.along;
      // Never backwards: a fix behind what is shown holds the marker where it is.
      const to = Math.max(from, pr.along);
      const speed = fix.speed != null && fix.speed > 0 ? fix.speed : (to - from) / (this.gapMs / 1000);
      this.leg = { kind: 'route', from, to, t0: now, ms: this.gapMs, speed };
      this.progress = to;
    } else {
      this.leg = { kind: 'line', from: cur, to: fix, t0: now, ms: Math.min(this.gapMs, DEFAULT_GLIDE_MS * 2) };
    }
    this.shown = cur;
  }

  /** Where to draw the marker at `now` (ms). */
  state(now: number): FollowState {
    const leg = this.leg;
    if (!leg) return this.shown ?? { lat: 0, lng: 0, heading: null };
    const t = (now - leg.t0) / leg.ms;
    let pos: FollowState;
    if (leg.kind === 'route' && this.route) {
      let along = leg.from + (leg.to - leg.from) * Math.min(1, Math.max(0, t));
      if (t > 1) {
        // Late fix: dead-reckon at the last speed for at most 3 s, never past the route's end.
        const extra = Math.min(now - leg.t0 - leg.ms, DEAD_RECKON_MS) / 1000;
        along = Math.min(this.route.length, leg.to + Math.max(0, leg.speed) * extra);
      }
      this.progress = Math.max(this.progress, along);
      pos = this.route.at(along);
    } else if (leg.kind === 'line') {
      const e = 1 - Math.pow(1 - Math.min(1, Math.max(0, t)), 3);
      pos = { lat: leg.from.lat + (leg.to.lat - leg.from.lat) * e, lng: leg.from.lng + (leg.to.lng - leg.from.lng) * e, heading: this.fixHeading };
    } else {
      pos = this.shown ?? { lat: 0, lng: 0, heading: null };
    }
    const target = pos.heading ?? this.fixHeading;
    const prev = this.shown?.heading;
    // Ease the bearing: close a fraction of the gap per frame (≈ 120 ms time constant).
    const heading = target == null ? (prev ?? null) : prev == null || this.reduceMotion ? target : lerpAngleDeg(prev, target, 0.25);
    this.shown = { lat: pos.lat, lng: pos.lng, heading };
    return this.shown;
  }

  /** True while the marker is still moving (glide or dead reckoning) — callers can stop animating otherwise. */
  moving(now: number): boolean {
    const leg = this.leg;
    if (!leg) return false;
    return now - leg.t0 < leg.ms + (leg.kind === 'route' ? DEAD_RECKON_MS : 0);
  }
}
