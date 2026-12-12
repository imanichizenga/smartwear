'use client';

import { useEffect, useMemo, useRef, useState, type ReactNode } from 'react';
import dynamic from 'next/dynamic';
import { useQuery } from '@tanstack/react-query';
import { AdvancedMarker, APIProvider, CollisionBehavior, ColorScheme, Map as GMap, Polygon, Polyline, useMap } from '@vis.gl/react-google-maps';
import { Minus, Plus, Scan } from 'lucide-react';
import { trafficSegments, type TrafficInterval } from '@smartwear/shared';
import { api } from '@/lib/api';
import { cn } from '@/lib/cn';
import { boundsOf, decodePolyline, type LatLng } from '@/lib/geo';
import { LABEL_H, labelScale, labelWidth, placeLabels, type Placement } from '@/lib/live-ops';
import { ClusterBubble, clusterMarkers, clusterPoints, HeatCanvas, heatRadiusPx, LayerToggles, type HeatPoint, type MapLayerOptions, type MarkerCluster } from './map-layers';
import { MarkerDot, type MarkerKind, type RiderState } from './markers';
import { devTilesAllowed, reportAdminMapLoad } from './map-telemetry';
import { useGlide } from './use-glide';

// Leaflet only loads when the dev tile fallback is actually used (maps.provider = simulation, non-production).
const OsmLiveMap = dynamic(() => import('./osm-live-map').then((m) => m.OsmLiveMap), { ssr: false, loading: () => <div className="sw-skeleton absolute inset-0 rounded-none" /> });

export interface MapMarker {
  id: string;
  kind: MarkerKind;
  position: LatLng;
  heading?: number | null;
  /** Riders on a job: their route — the dot moves along it between fixes. */
  track?: LatLng[] | null;
  state?: RiderState;
  label?: string;
  selected?: boolean;
  dimmed?: boolean;
  dropTarget?: boolean;
  onClick?: () => void;
  /** Accepts HTML5 drops (drag an order onto a rider). */
  onDrop?: (data: string) => void;
  /** The pin itself can be dragged (fine-tuning a store's position); called with where it was dropped. */
  onDragEnd?: (p: LatLng) => void;
}
export interface MapRoute {
  id: string;
  /** Encoded polyline or points. */
  path: string | LatLng[];
  tone?: 'primary' | 'secondary';
  dashed?: boolean;
  /** Maps §4: speed reading intervals for `path` — slow drawn amber, jams deep red, over the route. */
  traffic?: TrafficInterval[] | null;
}

/** Maps §4: slow (amber) and jammed (deep red) stretches over a projected route — the SVG renderers (plan view, OSM). */
export function TrafficSvg({ pts, traffic, width }: { pts: { x: number; y: number }[]; traffic?: TrafficInterval[] | null; width: number }) {
  return (
    <>
      {trafficSegments(pts, traffic).map((t, k) => (
        <path key={k} data-traffic={t.speed} d={t.points.map((p, i) => `${i ? 'L' : 'M'}${p.x.toFixed(1)},${p.y.toFixed(1)}`).join(' ')} fill="none" stroke={`var(${TRAFFIC_VAR[t.speed]})`} strokeWidth={width} strokeLinecap="round" strokeLinejoin="round" />
      ))}
    </>
  );
}

const TRAFFIC_VAR = { SLOW: '--sw-map-traffic-slow', TRAFFIC_JAM: '--sw-map-traffic-jam' } as const;
const cssVar = (v: string, fallback: string) => (typeof document === 'undefined' ? fallback : getComputedStyle(document.documentElement).getPropertyValue(v).trim() || fallback);
/** A chip on a route (Live Operations: "#RJ-1042 · 6 min"), placed at `position` and nudged off other chips. */
export interface MapLabel {
  id: string;
  position: LatLng;
  text: string;
  tone?: 'ink' | 'danger' | 'warning' | 'muted';
  selected?: boolean;
  /** Higher survives overlap culling (selected always shows). */
  priority?: number;
  onClick?: () => void;
}
export interface MapPadding {
  top: number;
  right: number;
  bottom: number;
  left: number;
}
export interface MapZone {
  id: string;
  name: string;
  /** [lng, lat] pairs, as the API sends them. */
  polygon: [number, number][];
  color: string;
}
export interface LiveMapProps {
  markers: MapMarker[];
  routes?: MapRoute[];
  zones?: MapZone[];
  /** Changing this re-fits the camera to everything on the map (or to `fitTo`). */
  fitKey?: string;
  /** Fit these points instead of everything (e.g. the selected job's store, rider and client). */
  fitTo?: LatLng[] | null;
  /** Space covered by panels over the map (a drawer on the right): fits keep content clear of it. */
  padding?: Partial<MapPadding>;
  labels?: MapLabel[];
  /** Follow mode: the camera keeps this point centred (in the unpadded area) as it moves. */
  follow?: LatLng | null;
  /** The user dragged the map (Live Operations drops follow mode). */
  onUserPan?: () => void;
  className?: string;
  overlay?: ReactNode;
  /** Map click (set a pin). */
  onMapClick?: (p: LatLng) => void;
  /** Fallback centre when there is nothing to show (Dar es Salaam). */
  center?: LatLng;
  /** Maps §6: merge nearby riders / drop-offs into count bubbles when zoomed out (Live Operations). */
  cluster?: boolean;
  /** Maps §6: demand heatmap cells (Live Operations), drawn under the pins. */
  heat?: HeatPoint[] | null;
  /** Maps §6: which layer toggles to offer over the map. */
  layers?: MapLayerOptions;
}

/** What the renderers get on top of the props: the current layer switches. */
type RendererProps = LiveMapProps & { traffic?: boolean; satellite?: boolean };

interface MapsConfig {
  browserApiKey: string | null;
  mapId: string | null;
  regionCode: string;
  language: string;
  provider?: 'google' | 'simulation';
}

export const DAR: LatLng = { lat: -6.7924, lng: 39.2083 };
export const toPath = (p: MapRoute['path']) => (typeof p === 'string' ? decodePolyline(p) : p);

/**
 * One map for every admin screen: OpenStreetMap tiles while maps.provider = simulation (non-production builds only),
 * Google when a browser key is configured, otherwise a schematic plan view.
 */
export function LiveMap(props: LiveMapProps) {
  const { data: cfg, isPending } = useQuery({ queryKey: ['maps-config'], queryFn: () => api<MapsConfig>('/admin/maps/config'), staleTime: 10 * 60_000 });
  const dark = useDark();
  const renderer = isPending ? null : devTilesAllowed && cfg?.provider === 'simulation' ? 'leaflet' : cfg?.browserApiKey ? 'google' : 'plan';
  useEffect(() => {
    if (renderer === 'plan') reportAdminMapLoad('ready', 'plan');
  }, [renderer]);
  const [traffic, setTraffic] = useState(false);
  const [satellite, setSatellite] = useState(false);
  const r: RendererProps = { ...props, traffic, satellite };
  const pad4 = padOf(props.padding);
  return (
    <div className={cn('relative overflow-hidden bg-canvas', props.className)}>
      {renderer === null ? <div className="sw-skeleton absolute inset-0 rounded-none" /> : renderer === 'leaflet' ? <OsmLiveMap {...r} dark={dark} /> : renderer === 'google' ? <GoogleLiveMap {...r} cfg={cfg!} /> : <SchematicMap {...r} />}
      {props.layers && renderer && (
        <LayerToggles options={props.layers} google={renderer === 'google'} traffic={traffic} satellite={satellite} onTraffic={setTraffic} onSatellite={setSatellite} style={{ top: pad4.top + 12, left: pad4.left + 12 }} />
      )}
      {props.overlay}
    </div>
  );
}

/* ================================================================== Google */
function useDark() {
  const [dark, setDark] = useState(false);
  useEffect(() => {
    const read = () => setDark(document.documentElement.dataset.theme === 'dark' || (!document.documentElement.dataset.theme && window.matchMedia('(prefers-color-scheme: dark)').matches));
    read();
    const mo = new MutationObserver(read);
    mo.observe(document.documentElement, { attributes: true, attributeFilter: ['data-theme'] });
    return () => mo.disconnect();
  }, []);
  return dark;
}

function GoogleLiveMap({ markers, routes = [], zones = [], fitKey, fitTo, padding, labels = [], follow, onUserPan, onMapClick, center = DAR, cfg, cluster, heat, traffic, satellite }: RendererProps & { cfg: MapsConfig }) {
  const dark = useDark();
  return (
    <APIProvider apiKey={cfg.browserApiKey!} region={cfg.regionCode.toUpperCase()} language={cfg.language}>
      <GMap
        className="absolute inset-0"
        mapId={cfg.mapId ?? 'DEMO_MAP_ID'}
        defaultCenter={center}
        defaultZoom={13}
        gestureHandling="greedy"
        disableDefaultUI
        clickableIcons={false}
        colorScheme={dark ? ColorScheme.DARK : ColorScheme.LIGHT}
        mapTypeId={satellite ? 'hybrid' : 'roadmap'}
        onClick={(e) => e.detail.latLng && onMapClick?.(e.detail.latLng)}
        onDragstart={() => onUserPan?.()}
      >
        {zones.map((z) => (
          <Polygon key={z.id} clickable={false} paths={[z.polygon.map(([lng, lat]) => ({ lat, lng }))]} strokeColor={z.color} strokeOpacity={0.7} strokeWeight={1.5} fillColor={z.color} fillOpacity={0.08} />
        ))}
        {routes.map((r) =>
          r.dashed ? (
            <Polyline key={r.id} path={toPath(r.path)} strokeOpacity={0} icons={[{ icon: { path: 'M 0,-1 0,1', strokeOpacity: 0.8, strokeColor: '#B8955A', scale: 3 }, offset: '0', repeat: '12px' }]} />
          ) : (
            <Polyline key={r.id} path={toPath(r.path)} strokeColor={r.tone === 'secondary' ? '#B8955A' : dark ? '#F5F2EC' : '#0B0B0C'} strokeOpacity={0.9} strokeWeight={4} />
          ),
        )}
        {routes.flatMap((r) =>
          r.dashed || r.tone === 'secondary'
            ? []
            : trafficSegments(toPath(r.path), r.traffic).map((t, k) => (
                <Polyline key={`${r.id}-t${k}`} path={t.points} strokeColor={cssVar(TRAFFIC_VAR[t.speed], t.speed === 'SLOW' ? '#D08A1E' : '#A3241E')} strokeOpacity={1} strokeWeight={4} zIndex={3} />
              )),
        )}
        <GoogleMarkerLayers markers={markers} cluster={!!cluster} heat={heat ?? null} traffic={!!traffic} />
        <FitBounds markers={markers} routes={routes} fitKey={fitKey} fitTo={fitTo} padding={padding} />
        <Follow follow={follow} padding={padding} />
        {labels.length > 0 && <GoogleLabels labels={labels} />}
        <MapReady />
      </GMap>
    </APIProvider>
  );
}

/**
 * Pins, cluster bubbles, the heatmap canvas and the traffic layer on the Google map. A projection overlay gives the
 * same screen-pixel clustering and heatmap as the other renderers.
 */
function GoogleMarkerLayers({ markers, cluster, heat, traffic }: { markers: MapMarker[]; cluster: boolean; heat: HeatPoint[] | null; traffic: boolean }) {
  const map = useMap();
  // The overlay lives in state (set once Google adds it) so render can project through it.
  const [overlay, setOverlay] = useState<google.maps.OverlayView | null>(null);
  const [frame, setFrame] = useState(0);
  useEffect(() => {
    if (!map) return;
    const o = new google.maps.OverlayView();
    o.onAdd = () => setOverlay(o);
    o.draw = () => setFrame((n) => n + 1);
    o.onRemove = () => setOverlay(null);
    o.setMap(map);
    const l = map.addListener('bounds_changed', () => setFrame((n) => n + 1));
    return () => {
      l.remove();
      o.setMap(null);
    };
  }, [map]);
  // Google's live traffic layer (Maps JavaScript API TrafficLayer).
  useEffect(() => {
    if (!map || !traffic) return;
    const t = new google.maps.TrafficLayer();
    t.setMap(map);
    return () => t.setMap(null);
  }, [map, traffic]);
  const project = (p: LatLng) => {
    const pt = overlay?.getProjection()?.fromLatLngToContainerPixel(new google.maps.LatLng(p.lat, p.lng));
    return pt ? { x: pt.x, y: pt.y } : null;
  };
  const zoom = map?.getZoom() ?? 13;
  const ready = !!overlay?.getProjection();
  const { singles, clusters } = cluster && ready ? clusterMarkers(markers, project, zoom) : { singles: markers, clusters: [] };
  const div = map?.getDiv();
  return (
    <>
      {heat && ready && div && (
        <div className="pointer-events-none absolute inset-0 z-[1]">
          <HeatCanvas points={heat} project={project} width={div.clientWidth} height={div.clientHeight} radiusPx={heatRadiusPx(zoom)} frame={frame} />
        </div>
      )}
      {singles.map((m) => (
        <GoogleMarker key={m.id} m={m} />
      ))}
      {clusters.map((c) => (
        <AdvancedMarker key={c.id} position={c.position} zIndex={35} anchorPoint={['50%', '50%']} collisionBehavior={CollisionBehavior.REQUIRED}>
          <ClusterBubble c={c} onZoom={(cl) => { const b = new google.maps.LatLngBounds(); clusterPoints(cl).forEach((p) => b.extend(p)); map?.fitBounds(b, 80); }} />
        </AdvancedMarker>
      ))}
    </>
  );
}

const COLLISION: Partial<Record<MarkerKind, CollisionBehavior>> = {
  rider: CollisionBehavior.REQUIRED_AND_HIDES_OPTIONAL,
  client: CollisionBehavior.REQUIRED,
  store: CollisionBehavior.OPTIONAL_AND_HIDES_LOWER_PRIORITY,
};

function GoogleMarker({ m }: { m: MapMarker }) {
  const g = useGlide(m.position, m.heading, m.track);
  return (
    <AdvancedMarker
      position={g.pos}
      onClick={m.onClick}
      zIndex={m.selected ? 40 : m.kind === 'rider' ? 30 : m.kind === 'client' ? 20 : 10}
      // Maps §6: when pins collide, store pins (and their labels) give way first; riders and drop-offs always show.
      collisionBehavior={COLLISION[m.kind] ?? CollisionBehavior.REQUIRED}
      anchorPoint={['50%', '50%']}
      draggable={!!m.onDragEnd}
      onDragEnd={(e) => e.latLng && m.onDragEnd?.({ lat: e.latLng.lat(), lng: e.latLng.lng() })}
    >
      <DropZone onDrop={m.onDrop}>
        <MarkerDot kind={m.kind} heading={g.heading} state={m.state} label={m.label} selected={m.selected} dimmed={m.dimmed} dropTarget={m.dropTarget} />
      </DropZone>
    </AdvancedMarker>
  );
}

/** Reports the first rendered Google map (and a rejected key) to Settings → Google Maps → Last map load. */
function MapReady() {
  const map = useMap();
  useEffect(() => {
    if (!map) return;
    const w = window as unknown as { gm_authFailure?: () => void };
    w.gm_authFailure = () => reportAdminMapLoad('failed', 'google', 'Google Maps JavaScript API rejected the admin map key (gm_authFailure) — check its HTTP-referrer restrictions');
    const l = google.maps.event.addListenerOnce(map, 'tilesloaded', () => reportAdminMapLoad('ready', 'google'));
    return () => l.remove();
  }, [map]);
  return null;
}

function FitBounds({ markers, routes, fitKey, fitTo, padding }: { markers: MapMarker[]; routes: MapRoute[]; fitKey?: string; fitTo?: LatLng[] | null; padding?: Partial<MapPadding> }) {
  const map = useMap();
  const done = useRef<string | undefined>(undefined);
  useEffect(() => {
    if (!map || done.current === (fitKey ?? 'once')) return;
    const pts = fitTo?.length ? fitTo : [...markers.map((m) => m.position), ...routes.flatMap((r) => toPath(r.path))];
    const b = boundsOf(pts);
    if (!b) return;
    done.current = fitKey ?? 'once';
    const p = padOf(padding);
    if (pts.length === 1) {
      map.setCenter(pts[0]!);
      map.setZoom(15);
    } else map.fitBounds({ north: b.n, south: b.s, east: b.e, west: b.w }, { top: p.top + 64, right: p.right + 64, bottom: p.bottom + 64, left: p.left + 64 });
  }, [map, markers, routes, fitKey, fitTo, padding]);
  return null;
}

/** Follow mode: pan so the point sits in the middle of the area not covered by panels. */
function Follow({ follow, padding }: { follow?: LatLng | null; padding?: Partial<MapPadding> }) {
  const map = useMap();
  const key = follow ? `${follow.lat.toFixed(6)},${follow.lng.toFixed(6)}` : '';
  useEffect(() => {
    if (!map || !follow) return;
    const p = padOf(padding);
    if ((map.getZoom() ?? 0) < 15) map.setZoom(15);
    map.panTo(follow);
    map.panBy((p.right - p.left) / 2, (p.bottom - p.top) / 2);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [map, key]);
  return null;
}

/** Route chips on Google: the same layout pass, with points projected through the map's own projection. */
function GoogleLabels({ labels }: { labels: MapLabel[] }) {
  const map = useMap();
  const [, setTick] = useState(0);
  useEffect(() => {
    if (!map) return;
    const l = map.addListener('bounds_changed', () => setTick((n) => n + 1));
    return () => l.remove();
  }, [map]);
  const proj = map?.getProjection();
  const bounds = map?.getBounds();
  const div = map?.getDiv();
  if (!map || !proj || !bounds || !div) return null;
  const z = 2 ** (map.getZoom() ?? 13);
  const nw = proj.fromLatLngToPoint({ lat: bounds.getNorthEast().lat(), lng: bounds.getSouthWest().lng() })!;
  const project = (p: LatLng) => {
    const w = proj.fromLatLngToPoint(p)!;
    return { x: (w.x - nw.x) * z, y: (w.y - nw.y) * z };
  };
  return (
    <div className="pointer-events-none absolute inset-0 z-[5] [&_button]:pointer-events-auto">
      <LabelLayer labels={labels} project={project} zoom={map.getZoom() ?? 13} size={{ w: div.clientWidth, h: div.clientHeight }} />
    </div>
  );
}

function DropZone({ onDrop, children }: { onDrop?: (d: string) => void; children: ReactNode }) {
  const [over, setOver] = useState(false);
  if (!onDrop) return <>{children}</>;
  return (
    <span
      className={cn('block rounded-full p-2 transition-transform duration-150', over && 'scale-125')}
      onDragOver={(e) => {
        e.preventDefault();
        setOver(true);
      }}
      onDragLeave={() => setOver(false)}
      onDrop={(e) => {
        e.preventDefault();
        setOver(false);
        const d = e.dataTransfer.getData('text/plain');
        if (d) onDrop(d);
      }}
    >
      {children}
    </span>
  );
}

/* ================================================================== Schematic (no API key) */
/**
 * Web-Mercator plan view drawn in SVG + HTML pins: zones, routes and live pins, with wheel/drag zoom.
 * Used until a Google Maps browser key is added, so dispatch keeps working on day one.
 */
function SchematicMap({ markers, routes = [], zones = [], fitKey, fitTo, padding, labels = [], follow, onUserPan, onMapClick, center = DAR, cluster, heat }: RendererProps) {
  const pad4 = padOf(padding);
  const ref = useRef<HTMLDivElement>(null);
  const [size, setSize] = useState({ w: 800, h: 500 });
  const [view, setView] = useState({ k: 1, x: 0, y: 0 });
  const drag = useRef<{ x: number; y: number; vx: number; vy: number; moved: boolean } | null>(null);

  useEffect(() => {
    const el = ref.current;
    if (!el) return;
    const ro = new ResizeObserver(([e]) => setSize({ w: e!.contentRect.width, h: e!.contentRect.height }));
    ro.observe(el);
    return () => ro.disconnect();
  }, []);

  // Fit everything (markers, routes, zones) — or just `fitTo` — with padding; recomputed on fitKey.
  const hasMarkers = markers.length > 0;
  const frame = useMemo(() => {
    const pts = fitTo?.length ? fitTo : [...markers.map((m) => m.position), ...routes.flatMap((r) => toPath(r.path)), ...zones.flatMap((z) => z.polygon.map(([lng, lat]) => ({ lat, lng })))];
    const b = boundsOf(pts.length ? pts : [center]) ?? { n: center.lat, s: center.lat, e: center.lng, w: center.lng };
    const pad = fitTo?.length ? 0.0015 : 0.004;
    return { n: merc(b.n + pad), s: merc(b.s - pad), e: b.e + pad, w: b.w - pad };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [fitKey, zones.length, hasMarkers]);
  const tween = useRef<number | null>(null);
  const animateTo = (target: { k: number; x: number; y: number }) => {
    if (tween.current) cancelAnimationFrame(tween.current);
    const reduce = typeof window !== 'undefined' && window.matchMedia('(prefers-reduced-motion: reduce)').matches;
    if (reduce) return setView(target);
    const from = { ...viewRef.current };
    const t0 = performance.now();
    const step = (t: number) => {
      const e = Math.min(1, (t - t0) / 600);
      const k = 1 - Math.pow(1 - e, 3);
      setView({ k: from.k + (target.k - from.k) * k, x: from.x + (target.x - from.x) * k, y: from.y + (target.y - from.y) * k });
      if (e < 1) tween.current = requestAnimationFrame(step);
    };
    tween.current = requestAnimationFrame(step);
  };
  const viewRef = useRef(view);
  useEffect(() => {
    viewRef.current = view;
  }, [view]);
  useEffect(() => {
    const t = setTimeout(() => animateTo({ k: 1, x: 0, y: 0 }), 0);
    return () => clearTimeout(t);
  }, [fitKey]);

  const edge = 48;
  // The visible area: the map minus panels over it; fitted content is centred there.
  const inner = { w: Math.max(120, size.w - pad4.left - pad4.right), h: Math.max(120, size.h - pad4.top - pad4.bottom) };
  const cx = pad4.left + inner.w / 2;
  const cy = pad4.top + inner.h / 2;
  const scale = Math.min((inner.w - edge * 2) / Math.max(1e-6, frame.e - frame.w), (inner.h - edge * 2) / Math.max(1e-6, (frame.n - frame.s) * (180 / Math.PI)));
  const base = (p: LatLng) => ({ x: (p.lng - (frame.w + frame.e) / 2) * scale, y: -(merc(p.lat) - (frame.n + frame.s) / 2) * (180 / Math.PI) * scale });
  const project = (p: LatLng) => {
    const b = base(p);
    return { x: cx + (b.x * view.k + view.x), y: cy + (b.y * view.k + view.y) };
  };
  const unproject = (sx: number, sy: number): LatLng => {
    const x = (sx - cx - view.x) / view.k / scale;
    const y = -(sy - cy - view.y) / view.k / scale / (180 / Math.PI);
    return { lng: x + (frame.w + frame.e) / 2, lat: unmerc(y + (frame.n + frame.s) / 2) };
  };
  const zoom = (f: number, px = cx, py = cy) =>
    setView((v) => {
      const k = Math.min(12, Math.max(0.5, v.k * f));
      const r = k / v.k;
      return { k, x: (v.x - (px - cx)) * r + (px - cx), y: (v.y - (py - cy)) * r + (py - cy) };
    });
  // Follow mode: keep the point centred in the visible area (and at least street-level zoom).
  const followKey = follow ? `${follow.lat.toFixed(6)},${follow.lng.toFixed(6)}` : '';
  useEffect(() => {
    if (!follow) return;
    const k = Math.max(viewRef.current.k, 2.5);
    const b = base(follow);
    animateTo({ k, x: -b.x * k, y: -b.y * k });
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [followKey]);
  // Map zoom equivalent (256 px tiles) for the label scale.
  const zoomLevel = Math.log2((scale * view.k * 360) / 256);
  const grid = 40 * view.k;

  return (
    <div
      ref={ref}
      className="absolute inset-0 cursor-grab touch-none select-none active:cursor-grabbing"
      style={{
        backgroundColor: 'var(--sw-canvas)',
        backgroundImage: 'radial-gradient(circle, color-mix(in srgb, var(--sw-ink) 9%, transparent) 1px, transparent 1.2px)',
        backgroundSize: `${grid}px ${grid}px`,
        backgroundPosition: `${(cx + view.x) % grid}px ${(cy + view.y) % grid}px`,
      }}
      onWheel={(e) => {
        const r = ref.current!.getBoundingClientRect();
        zoom(e.deltaY < 0 ? 1.15 : 1 / 1.15, e.clientX - r.left, e.clientY - r.top);
      }}
      onPointerDown={(e) => {
        drag.current = { x: e.clientX, y: e.clientY, vx: view.x, vy: view.y, moved: false };
        (e.target as HTMLElement).setPointerCapture?.(e.pointerId);
      }}
      onPointerMove={(e) => {
        const d = drag.current;
        if (!d) return;
        if (!d.moved && Math.abs(e.clientX - d.x) + Math.abs(e.clientY - d.y) > 3) {
          d.moved = true;
          onUserPan?.();
        }
        setView((v) => ({ ...v, x: d.vx + e.clientX - d.x, y: d.vy + e.clientY - d.y }));
      }}
      onPointerUp={(e) => {
        const d = drag.current;
        drag.current = null;
        if (d && !d.moved && onMapClick && e.target === ref.current) {
          const r = ref.current!.getBoundingClientRect();
          onMapClick(unproject(e.clientX - r.left, e.clientY - r.top));
        }
      }}
    >
      {heat && <HeatCanvas points={heat} project={project} width={size.w} height={size.h} radiusPx={heatRadiusPx(zoomLevel)} frame={`${view.k},${view.x},${view.y}`} />}
      <svg className="pointer-events-none absolute inset-0" width={size.w} height={size.h} aria-hidden>
        {zones.map((z) => (
          <g key={z.id}>
            <polygon points={z.polygon.map(([lng, lat]) => { const p = project({ lat, lng }); return `${p.x},${p.y}`; }).join(' ')} fill={z.color} fillOpacity={0.07} stroke={z.color} strokeOpacity={0.65} strokeWidth={1.25} strokeDasharray="5 4" />
          </g>
        ))}
        {routes.map((r) => {
          const pts = toPath(r.path).map(project);
          if (pts.length < 2) return null;
          const d = pts.map((p, i) => `${i ? 'L' : 'M'}${p.x.toFixed(1)},${p.y.toFixed(1)}`).join(' ');
          return r.dashed ? (
            <path key={r.id} d={d} fill="none" stroke="var(--sw-map-route-secondary)" strokeWidth={2.5} strokeDasharray="2 7" strokeLinecap="round" />
          ) : (
            <g key={r.id}>
              <path d={d} fill="none" stroke="var(--sw-surface)" strokeWidth={8} strokeLinecap="round" strokeLinejoin="round" />
              <path d={d} fill="none" stroke={r.tone === 'secondary' ? 'var(--sw-map-route-secondary)' : 'var(--sw-map-route)'} strokeWidth={3.5} strokeLinecap="round" strokeLinejoin="round" className="sw-route-draw" />
              {r.tone !== 'secondary' && <TrafficSvg pts={pts} traffic={r.traffic} width={3.5} />}
            </g>
          );
        })}
      </svg>
      {zones.map((z) => {
        const c = z.polygon.reduce((a, [lng, lat]) => ({ lat: a.lat + lat / z.polygon.length, lng: a.lng + lng / z.polygon.length }), { lat: 0, lng: 0 });
        const p = project(c);
        return (
          <span key={`zl-${z.id}`} className="label-caps pointer-events-none absolute -translate-x-1/2 -translate-y-1/2 text-[10px]" style={{ left: p.x, top: p.y, color: z.color, opacity: 0.85 }}>
            {z.name}
          </span>
        );
      })}
      <ClusteredPins markers={markers} cluster={!!cluster} project={project} unproject={unproject} zoom={zoomLevel} onZoom={(c) => {
        const b = boundsOf(clusterPoints(c));
        if (!b) return;
        const mid = base({ lat: (b.n + b.s) / 2, lng: (b.e + b.w) / 2 });
        const k = Math.min(12, viewRef.current.k * 2.5);
        animateTo({ k, x: -mid.x * k, y: -mid.y * k });
      }} />
      <LabelLayer labels={labels} project={project} zoom={zoomLevel} size={size} />
      <div className="absolute bottom-3 flex flex-col overflow-hidden rounded-sm border border-hairline bg-surface shadow-floating transition-[right] duration-300" style={{ right: pad4.right + 12 }} onPointerDown={(e) => e.stopPropagation()}>
        <button type="button" aria-label="Zoom in" onClick={() => zoom(1.4)} className="flex size-9 items-center justify-center hover:bg-ink/5"><Plus className="size-4" strokeWidth={1.5} /></button>
        <button type="button" aria-label="Zoom out" onClick={() => zoom(1 / 1.4)} className="flex size-9 items-center justify-center border-t border-hairline hover:bg-ink/5"><Minus className="size-4" strokeWidth={1.5} /></button>
        <button type="button" aria-label="Fit everything" onClick={() => animateTo({ k: 1, x: 0, y: 0 })} className="flex size-9 items-center justify-center border-t border-hairline hover:bg-ink/5"><Scan className="size-4" strokeWidth={1.5} /></button>
      </div>
      <p className="pointer-events-none absolute bottom-3 max-w-[60%] text-[11px] text-subtle" style={{ left: pad4.left + 12 }}>Plan view · add a Google Maps browser key in Settings → Maps for street maps</p>
    </div>
  );
}

/** HTML pins for the SVG renderers (plan view, OSM), with cluster bubbles when zoomed out. */
export function ClusteredPins({ markers, cluster, project, unproject, zoom, onZoom }: { markers: MapMarker[]; cluster: boolean; project: (p: LatLng) => { x: number; y: number }; unproject?: (x: number, y: number) => LatLng; zoom: number; onZoom: (c: MarkerCluster) => void }) {
  const { singles, clusters } = cluster ? clusterMarkers(markers, project, zoom) : { singles: markers, clusters: [] };
  return (
    <>
      {singles.map((m) => (
        <SchematicPin key={m.id} m={m} project={project} unproject={unproject} />
      ))}
      {clusters.map((c) => {
        const p = project(c.position);
        return (
          <div key={c.id} className="absolute -translate-x-1/2 -translate-y-1/2" style={{ left: p.x, top: p.y, zIndex: 40 }}>
            <ClusterBubble c={c} onZoom={onZoom} />
          </div>
        );
      })}
    </>
  );
}

export function SchematicPin({ m, project, unproject }: { m: MapMarker; project: (p: LatLng) => { x: number; y: number }; unproject?: (x: number, y: number) => LatLng }) {
  const g = useGlide(m.position, m.heading, m.track);
  const p = project(g.pos);
  // Dragging (m.onDragEnd): the pin follows the pointer, then reports where it landed. The map never pans meanwhile.
  const [off, setOff] = useState<{ x: number; y: number } | null>(null);
  const start = useRef<{ x: number; y: number } | null>(null);
  const draggable = !!(m.onDragEnd && unproject);
  return (
    <div
      className={cn('absolute -translate-x-1/2 -translate-y-1/2', m.onClick && 'cursor-pointer', draggable && (off ? 'cursor-grabbing' : 'cursor-grab'), draggable && 'touch-none')}
      style={{ left: p.x + (off?.x ?? 0), top: p.y + (off?.y ?? 0), zIndex: off ? 40 : m.kind === 'rider' ? 30 : m.kind === 'client' ? 20 : 10 }}
      onPointerDown={(e) => {
        e.stopPropagation();
        if (!draggable) return;
        start.current = { x: e.clientX, y: e.clientY };
        e.currentTarget.setPointerCapture(e.pointerId);
      }}
      onPointerMove={(e) => start.current && setOff({ x: e.clientX - start.current.x, y: e.clientY - start.current.y })}
      onPointerUp={() => {
        if (start.current && off && Math.abs(off.x) + Math.abs(off.y) > 2) m.onDragEnd!(unproject!(p.x + off.x, p.y + off.y));
        start.current = null;
        setOff(null);
      }}
      onClick={m.onClick}
      role={m.onClick ? 'button' : undefined}
      aria-label={draggable ? `${m.label ?? 'Pin'} — drag to move` : m.label}
      // The latest fix (not the gliding position): end-to-end tests read live movement from these.
      data-marker={m.kind}
      data-id={m.id}
      data-lat={m.position.lat.toFixed(6)}
      data-lng={m.position.lng.toFixed(6)}
    >
      <DropZone onDrop={m.onDrop}>
        <MarkerDot kind={m.kind} heading={g.heading} state={m.state} label={m.label} selected={m.selected} dimmed={m.dimmed} dropTarget={m.dropTarget} />
      </DropZone>
    </div>
  );
}

/* ================================================================== route labels */
export const padOf = (p?: Partial<MapPadding>): MapPadding => ({ top: p?.top ?? 0, right: p?.right ?? 0, bottom: p?.bottom ?? 0, left: p?.left ?? 0 });

/** Lays out every label (one pass, collision-nudged and culled) and draws the chips over a projected map. */
export function LabelLayer({ labels, project, zoom, size }: { labels: MapLabel[]; project: (p: LatLng) => { x: number; y: number }; zoom: number; size: { w: number; h: number } }) {
  const scale = labelScale(zoom);
  const boxes = labels.map((l) => {
    const p = project(l.position);
    return { id: l.id, x: p.x, y: p.y, w: labelWidth(l.text, scale), h: LABEL_H * scale, priority: l.selected ? 100 : (l.priority ?? 0) };
  });
  const placed = placeLabels(boxes, size);
  return (
    <>
      {labels.map((l, i) => (
        <RouteChip key={l.id} l={l} x={boxes[i]!.x} y={boxes[i]!.y} at={placed[l.id]!} scale={scale} />
      ))}
    </>
  );
}

export function RouteChip({ l, x, y, at, scale }: { l: MapLabel; x: number; y: number; at: Placement; scale: number }) {
  if (at.hidden) return null;
  const nudged = at.dx !== 0 || at.dy !== 0;
  return (
    <>
      {nudged && (
        <svg className="pointer-events-none absolute left-0 top-0 z-[35] overflow-visible" aria-hidden>
          <line x1={x} y1={y} x2={x + at.dx} y2={y + at.dy} stroke="var(--sw-ink)" strokeOpacity={0.35} strokeWidth={1} />
        </svg>
      )}
      <button
        type="button"
        onClick={(e) => {
          e.stopPropagation();
          l.onClick?.();
        }}
        onPointerDown={(e) => e.stopPropagation()}
        data-route-label={l.id}
        aria-label={`Open ${l.text}`}
        className={cn(
          'absolute z-[36] flex items-center gap-1.5 whitespace-nowrap rounded-full border px-2.5 font-semibold tabular shadow-floating transition-[transform,background-color,color] duration-300 ease-atelier hover:scale-[1.04]',
          l.selected ? 'border-ink bg-ink text-on-ink' : 'border-hairline bg-surface/96 text-ink backdrop-blur',
          !l.selected && l.tone === 'danger' && 'border-danger/50 text-danger',
          !l.selected && l.tone === 'warning' && 'border-warning/50',
          !l.selected && l.tone === 'muted' && 'text-muted',
        )}
        style={{ left: x, top: y, height: LABEL_H * scale, fontSize: 11.5 * scale, transform: `translate(calc(-50% + ${at.dx}px), calc(-50% + ${at.dy}px))` }}
      >
        {l.tone === 'danger' && <span className={cn('size-1.5 rounded-full', l.selected ? 'bg-on-ink' : 'bg-danger')} aria-hidden />}
        {l.tone === 'warning' && <span className="size-1.5 rounded-full bg-warning" aria-hidden />}
        {l.text}
      </button>
    </>
  );
}

function merc(lat: number) {
  const r = (lat * Math.PI) / 180;
  return Math.log(Math.tan(Math.PI / 4 + r / 2));
}
function unmerc(y: number) {
  return ((2 * Math.atan(Math.exp(y)) - Math.PI / 2) * 180) / Math.PI;
}
