'use client';

/**
 * Maps §6 — map layers shared by every admin renderer (Google, OpenStreetMap dev tiles, plan view): marker clustering
 * when zoomed out, the demand heatmap, and the layer toggles. Clustering and the heatmap work in screen pixels through
 * the renderer's own projection, so the three renderers show exactly the same thing.
 *
 * Google's HeatmapLayer and Drawing Library were decommissioned in May 2026 (docs/DECISIONS.md, Maps §6): the heatmap
 * is drawn here on a canvas (a few thousand aggregated cells — no WebGL dependency needed).
 */
import { useEffect, useRef, type ReactNode } from 'react';
import { Car, Flame, Globe2 } from 'lucide-react';
import { cn } from '@/lib/cn';
import type { LatLng } from '@/lib/geo';
import type { MapMarker } from './live-map';

export interface HeatPoint {
  lat: number;
  lng: number;
  weight: number;
}
export interface MarkerCluster {
  id: string;
  position: LatLng;
  count: number;
  riders: number;
  members: MapMarker[];
}
type Project = (p: LatLng) => { x: number; y: number } | null;

/** Below this zoom (wider than the city view, where route labels are the way in), riders and drop-offs close
 *  together merge into one bubble. */
export const CLUSTER_MAX_ZOOM = 12;

/**
 * Greedy pixel clustering: each marker joins the first cluster within `radius` px of its seed, else seeds a new
 * one. Stores, selected and draggable pins never cluster. Deterministic (input order), so bubbles don't flicker.
 */
export function clusterMarkers(markers: MapMarker[], project: Project, zoom: number, radius = 44): { singles: MapMarker[]; clusters: MarkerCluster[] } {
  if (zoom >= CLUSTER_MAX_ZOOM) return { singles: markers, clusters: [] };
  const singles: MapMarker[] = [];
  const groups: { x: number; y: number; members: MapMarker[] }[] = [];
  for (const m of markers) {
    const xy = m.kind === 'store' || m.selected || m.onDragEnd || m.onDrop ? null : project(m.position);
    if (!xy) {
      singles.push(m);
      continue;
    }
    const g = groups.find((c) => Math.hypot(c.x - xy.x, c.y - xy.y) <= radius);
    if (g) g.members.push(m);
    else groups.push({ x: xy.x, y: xy.y, members: [m] });
  }
  const clusters: MarkerCluster[] = [];
  for (const g of groups) {
    if (g.members.length === 1) {
      singles.push(g.members[0]!);
      continue;
    }
    const n = g.members.length;
    clusters.push({
      id: `cl-${g.members.map((m) => m.id).sort()[0]}`,
      position: { lat: g.members.reduce((a, m) => a + m.position.lat, 0) / n, lng: g.members.reduce((a, m) => a + m.position.lng, 0) / n },
      count: n,
      riders: g.members.filter((m) => m.kind === 'rider').length,
      members: g.members,
    });
  }
  return { singles, clusters };
}

/** Our cluster bubble: ink disc with the count; a blue ring when riders are inside. Click zooms in. */
export function ClusterBubble({ c, onZoom, style }: { c: MarkerCluster; onZoom: (c: MarkerCluster) => void; style?: React.CSSProperties }) {
  const size = Math.min(52, 30 + Math.log2(c.count) * 6);
  return (
    <button
      type="button"
      data-cluster={c.count}
      aria-label={`${c.count} on the map here${c.riders ? `, ${c.riders} rider${c.riders > 1 ? 's' : ''}` : ''} — zoom in`}
      onClick={(e) => {
        e.stopPropagation();
        onZoom(c);
      }}
      onPointerDown={(e) => e.stopPropagation()}
      className="flex items-center justify-center rounded-full bg-ink font-semibold text-on-ink shadow-floating transition-transform hover:scale-105"
      style={{ ...style, width: size, height: size, fontSize: 12, border: `3px solid ${c.riders ? 'var(--sw-map-rider)' : 'var(--sw-map-ring)'}` }}
    >
      {c.count}
    </button>
  );
}

/** Points of a cluster's members, for zooming the camera to them. */
export const clusterPoints = (c: MarkerCluster): LatLng[] => c.members.map((m) => m.position);

/* ------------------------------------------------------------------ heatmap */

/** Warm brand ramp (gold → amber → deep red), transparent at the cold end. */
const RAMP: [number, [number, number, number]][] = [
  [0, [184, 149, 90]],
  [0.45, [208, 138, 30]],
  [0.75, [196, 72, 38]],
  [1, [163, 36, 30]],
];

function rampAt(t: number): [number, number, number] {
  for (let i = 1; i < RAMP.length; i++) {
    const [t1, c1] = RAMP[i]!;
    const [t0, c0] = RAMP[i - 1]!;
    if (t <= t1) {
      const k = (t - t0) / (t1 - t0);
      return [c0[0] + (c1[0] - c0[0]) * k, c0[1] + (c1[1] - c0[1]) * k, c0[2] + (c1[2] - c0[2]) * k];
    }
  }
  return RAMP[RAMP.length - 1]![1];
}

/**
 * The demand heatmap on a canvas over the map: each cell adds a soft radial blob (alpha ∝ weight), then the
 * accumulated intensity is coloured with the brand ramp. `radiusPx` follows the zoom (≈ 2 cells wide).
 */
export function HeatCanvas({ points, project, width, height, radiusPx, frame }: { points: HeatPoint[]; project: Project; width: number; height: number; radiusPx: number; frame?: unknown }) {
  const ref = useRef<HTMLCanvasElement>(null);
  useEffect(() => {
    const cv = ref.current;
    if (!cv || !width || !height) return;
    const dpr = typeof window === 'undefined' ? 1 : Math.min(2, window.devicePixelRatio || 1);
    cv.width = Math.round(width * dpr);
    cv.height = Math.round(height * dpr);
    const ctx = cv.getContext('2d');
    if (!ctx) return;
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, width, height);
    if (!points.length) return;
    const max = Math.max(...points.map((p) => p.weight));
    const r = Math.max(18, Math.min(90, radiusPx));
    for (const p of points) {
      const xy = project(p);
      if (!xy || xy.x < -r || xy.y < -r || xy.x > width + r || xy.y > height + r) continue;
      const a = 0.3 + 0.55 * Math.sqrt(p.weight / max);
      const g = ctx.createRadialGradient(xy.x, xy.y, 0, xy.x, xy.y, r);
      g.addColorStop(0, `rgba(0,0,0,${a})`);
      g.addColorStop(1, 'rgba(0,0,0,0)');
      ctx.fillStyle = g;
      ctx.fillRect(xy.x - r, xy.y - r, r * 2, r * 2);
    }
    const img = ctx.getImageData(0, 0, cv.width, cv.height);
    const d = img.data;
    for (let i = 0; i < d.length; i += 4) {
      const alpha = d[i + 3]! / 255;
      if (alpha < 0.02) continue;
      const [cr, cg, cb] = rampAt(Math.min(1, alpha * 1.15));
      d[i] = cr;
      d[i + 1] = cg;
      d[i + 2] = cb;
      d[i + 3] = Math.min(220, 40 + alpha * 230);
    }
    ctx.putImageData(img, 0, 0);
  });
  // `frame` only forces a redraw when the camera moves.
  void frame;
  return <canvas ref={ref} data-heatmap={points.length} aria-hidden className="pointer-events-none absolute inset-0" style={{ width, height }} />;
}

/** ~220 m (two heatmap cells) in screen pixels at a zoom level, at Dar es Salaam's latitude. */
export const heatRadiusPx = (zoom: number) => (220 / (156543.03392 * Math.cos((6.8 * Math.PI) / 180))) * 2 ** zoom;

/* ------------------------------------------------------------------ layer toggles */

export interface MapLayerOptions {
  /** Offer Google's live traffic layer (Google renderer only). */
  traffic?: boolean;
  /** Offer satellite with labels (Google renderer only). */
  satellite?: boolean;
  /** Offer the demand heatmap: the parent fetches the points while it is on. */
  heat?: { on: boolean; onChange: (on: boolean) => void };
}

export function LayerToggles({ options, google, traffic, satellite, onTraffic, onSatellite, style }: { options: MapLayerOptions; google: boolean; traffic: boolean; satellite: boolean; onTraffic: (v: boolean) => void; onSatellite: (v: boolean) => void; style?: React.CSSProperties }) {
  const items: ReactNode[] = [];
  if (options.heat) items.push(<Toggle key="heat" label="Demand" icon={<Flame strokeWidth={1.5} />} on={options.heat.on} onClick={() => options.heat!.onChange(!options.heat!.on)} />);
  if (options.traffic && google) items.push(<Toggle key="traffic" label="Traffic" icon={<Car strokeWidth={1.5} />} on={traffic} onClick={() => onTraffic(!traffic)} />);
  if (options.satellite && google) items.push(<Toggle key="sat" label="Satellite" icon={<Globe2 strokeWidth={1.5} />} on={satellite} onClick={() => onSatellite(!satellite)} />);
  if (!items.length) return null;
  return (
    <div role="group" aria-label="Map layers" className="absolute z-[403] flex overflow-hidden rounded-sm border border-hairline bg-surface shadow-floating" style={style} onPointerDown={(e) => e.stopPropagation()}>
      {items}
    </div>
  );
}

function Toggle({ label, icon, on, onClick }: { label: string; icon: ReactNode; on: boolean; onClick: () => void }) {
  return (
    <button type="button" aria-pressed={on} onClick={onClick} className={cn('flex h-9 items-center gap-1.5 border-l border-hairline px-3 text-xs font-medium first:border-l-0 [&>svg]:size-4', on ? 'bg-ink text-on-ink' : 'hover:bg-ink/5')}>
      {icon}
      {label}
    </button>
  );
}
