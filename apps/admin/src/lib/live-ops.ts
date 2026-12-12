/**
 * Live Operations (M5): pure helpers — route label placement (midpoint + collision nudging + culling), label scale
 * by zoom, the problem rules (mirrors `delivery/live_ops.py::job_problems`, re-evaluated every few seconds so
 * "stuck" and "rider offline" appear without waiting for a server event), and the alert chime.
 */
import { distanceMeters, type LatLng } from './geo';
import type { DispatchBoard, DispatchJob, RiderAdmin } from './ops';

export type Problem = 'no_rider' | 'stuck' | 'rider_offline' | 'location_lost' | 'eta_blown';
export const PROBLEM_LABEL: Record<Problem, string> = { no_rider: 'No rider', stuck: 'Stuck', rider_offline: 'Rider offline', location_lost: 'Location lost', eta_blown: 'ETA blown' };
export const PROBLEM_ORDER: Problem[] = ['no_rider', 'rider_offline', 'location_lost', 'stuck', 'eta_blown'];
/** M10 §5: no fix for this long while holding a job (the server pushes the rider; the rider app warns). */
export const LOCATION_LOST_MS = 60_000;

/** The point halfway along a path (by distance), where the route's label sits. */
export function routeMidpoint(path: LatLng[]): LatLng | null {
  if (path.length === 0) return null;
  if (path.length === 1) return path[0]!;
  const seg: number[] = [];
  let total = 0;
  for (let i = 1; i < path.length; i++) {
    const d = distanceMeters(path[i - 1]!, path[i]!);
    seg.push(d);
    total += d;
  }
  if (total === 0) return path[0]!;
  let left = total / 2;
  for (let i = 0; i < seg.length; i++) {
    if (left <= seg[i]! || i === seg.length - 1) {
      const t = seg[i]! === 0 ? 0 : Math.min(1, left / seg[i]!);
      const a = path[i]!, b = path[i + 1]!;
      return { lat: a.lat + (b.lat - a.lat) * t, lng: a.lng + (b.lng - a.lng) * t };
    }
    left -= seg[i]!;
  }
  return path[path.length - 1]!;
}

export interface LabelBox {
  id: string;
  /** Anchor (the route midpoint) in screen pixels; the chip is centred on it. */
  x: number;
  y: number;
  w: number;
  h: number;
  /** Higher places first and is never culled at ≥ 100 (the selected route). */
  priority: number;
}
export interface Placement {
  dx: number;
  dy: number;
  hidden: boolean;
}

/** Rough chip width for a label at 11.5 px semibold (no DOM measuring in the layout pass). */
export const labelWidth = (text: string, scale = 1) => Math.round((text.length * 6.7 + 26) * scale);
export const LABEL_H = 24;

/**
 * Greedy collision nudging: by priority, each chip tries its anchor, then steps up/down (and a little sideways);
 * the first spot that overlaps nothing already placed wins. A chip with no free spot is culled (hidden) unless it is
 * the selected one. Off-screen anchors (outside `viewport` + margin) are culled too.
 */
export function placeLabels(items: LabelBox[], viewport?: { w: number; h: number }, gap = 4): Record<string, Placement> {
  const out: Record<string, Placement> = {};
  const placed: { l: number; t: number; r: number; b: number }[] = [];
  const sorted = [...items].sort((a, b) => b.priority - a.priority || a.id.localeCompare(b.id));
  for (const it of sorted) {
    if (viewport && (it.x < -it.w || it.y < -it.h || it.x > viewport.w + it.w || it.y > viewport.h + it.h) && it.priority < 100) {
      out[it.id] = { dx: 0, dy: 0, hidden: true };
      continue;
    }
    const step = it.h + gap;
    const tries: [number, number][] = [[0, 0], [0, -step], [0, step], [0, -2 * step], [0, 2 * step], [it.w * 0.6, 0], [-it.w * 0.6, 0], [it.w * 0.6, -step], [-it.w * 0.6, step]];
    let spot: [number, number] | null = null;
    for (const [dx, dy] of tries) {
      const r = { l: it.x + dx - it.w / 2, t: it.y + dy - it.h / 2, r: it.x + dx + it.w / 2, b: it.y + dy + it.h / 2 };
      if (!placed.some((p) => r.l < p.r + gap && r.r + gap > p.l && r.t < p.b + gap && r.b + gap > p.t)) {
        spot = [dx, dy];
        placed.push(r);
        break;
      }
    }
    if (!spot && it.priority >= 100) {
      spot = [0, 0];
      placed.push({ l: it.x - it.w / 2, t: it.y - it.h / 2, r: it.x + it.w / 2, b: it.y + it.h / 2 });
    }
    out[it.id] = spot ? { dx: spot[0], dy: spot[1], hidden: false } : { dx: 0, dy: 0, hidden: true };
  }
  return out;
}

/** Labels shrink when zoomed out and grow a little when zoomed in (map zoom ≈ 11 → 0.85, ≥ 16 → 1.1). */
export const labelScale = (zoom: number) => Math.min(1.1, Math.max(0.85, 0.85 + ((zoom - 11) / 5) * 0.25));

const minutes = (ms: number) => ms / 60_000;

/** The same rules as the server; `now` in ms. */
export function problemsOf(j: DispatchJob, rider: RiderAdmin | undefined, now: number, cfg: DispatchBoard['problemSettings']): Problem[] {
  const out: Problem[] = [];
  const waiting = j.status === 'SEARCHING' || j.status === 'OFFERED' || j.status === 'NO_RIDER';
  const holding = ['ACCEPTED', 'STARTED', 'AT_STORE', 'PICKED_UP', 'EN_ROUTE', 'ARRIVED'].includes(j.status);
  if (j.status === 'NO_RIDER' || (waiting && j.searchingSince && minutes(now - Date.parse(j.searchingSince)) >= cfg.noRiderAlertMinutes)) out.push('no_rider');
  if (holding && j.rider) {
    const seen = rider?.location?.at ? Date.parse(rider.location.at) : null;
    if (!rider || rider.presence === 'OFFLINE' || seen == null || minutes(now - seen) >= cfg.riderSilentMinutes) out.push('rider_offline');
    else if (now - seen >= LOCATION_LOST_MS) out.push('location_lost');
  }
  if (holding && j.lastStepAt && minutes(now - Date.parse(j.lastStepAt)) >= cfg.stuckMinutes) out.push('stuck');
  const active = !['DELIVERED', 'CANCELLED', 'REFUNDED', 'FAILED', 'PENDING_PAYMENT'].includes(j.orderStatus);
  if (j.promisedBy && active && minutes(now - Date.parse(j.promisedBy)) > cfg.etaGraceMinutes) out.push('eta_blown');
  return out;
}

/** A soft two-note chime (Web Audio — no asset to load); silent where audio is blocked until the user interacts. */
export function playChime(kind: 'new' | 'problem' = 'new') {
  try {
    const Ctx = window.AudioContext ?? (window as unknown as { webkitAudioContext?: typeof AudioContext }).webkitAudioContext;
    if (!Ctx) return;
    const ctx = new Ctx();
    const notes = kind === 'problem' ? [784, 523] : [659, 988];
    notes.forEach((f, i) => {
      const o = ctx.createOscillator();
      const g = ctx.createGain();
      o.type = 'sine';
      o.frequency.value = f;
      const t = ctx.currentTime + i * 0.16;
      g.gain.setValueAtTime(0, t);
      g.gain.linearRampToValueAtTime(0.18, t + 0.02);
      g.gain.exponentialRampToValueAtTime(0.0001, t + 0.5);
      o.connect(g).connect(ctx.destination);
      o.start(t);
      o.stop(t + 0.52);
    });
    setTimeout(() => void ctx.close(), 1200);
  } catch {
    /* audio unavailable */
  }
}
