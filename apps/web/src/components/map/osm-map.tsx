'use client';

import 'leaflet/dist/leaflet.css';
import { useEffect, useRef, useState } from 'react';
import type * as Leaflet from 'leaflet';
import { DAR, type LatLng } from '@/lib/geo';
import { cn } from '../ui/cn';
import { reportMapLoad } from './map-telemetry';
import { GlidingPin, Pin, RoutePath, TrafficPaths, type SwMapProps } from './sw-map';

/**
 * Development fallback while maps.provider = "simulation": OpenStreetMap tiles (debug/staging only, per the OSM tile
 * usage policy — attribution shown, no prefetching) toned to our silver / dark map styles. Pins and routes are the
 * very same HTML/SVG as the Google and plan renderers, drawn through Leaflet's projection — screens don't change.
 */
export function OsmMap({ markers = [], routes = [], padding = {}, fitKey, center, zoom = 15, interactive = true, onCameraIdle, onMoveStart, dark }: SwMapProps & { dark: boolean }) {
  const box = useRef<HTMLDivElement>(null);
  // The map lives in state (not a ref) so pins and routes can project through it during render.
  const [map, setMap] = useState<Leaflet.Map | null>(null);
  const [, setFrame] = useState(0);
  const cb = useRef({ onCameraIdle, onMoveStart });
  useEffect(() => {
    cb.current = { onCameraIdle, onMoveStart };
  }, [onCameraIdle, onMoveStart]);

  useEffect(() => {
    let cancelled = false;
    let m: Leaflet.Map | null = null;
    void import('leaflet').then((L) => {
      if (cancelled || !box.current) return;
      m = L.map(box.current, { zoomControl: false, attributionControl: true, center: center ?? markers[0]?.point ?? DAR, zoom, zoomSnap: 0.25, fadeAnimation: true });
      m.attributionControl.setPrefix(false);
      const tiles = L.tileLayer('https://tile.openstreetmap.org/{z}/{x}/{y}.png', { maxZoom: 19, attribution: '© <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a> contributors', crossOrigin: true });
      tiles.once('load', () => reportMapLoad('ready', 'leaflet'));
      tiles.once('tileerror', () => reportMapLoad('failed', 'leaflet', 'OpenStreetMap tiles could not be loaded'));
      tiles.addTo(m);
      const redraw = () => setFrame((n) => n + 1);
      m.on('move zoom resize viewreset', redraw);
      m.on('dragstart', () => cb.current.onMoveStart?.());
      m.on('moveend', () => {
        const c = m!.getCenter();
        cb.current.onCameraIdle?.({ lat: c.lat, lng: c.lng });
      });
      setMap(m);
    });
    return () => {
      cancelled = true;
      m?.remove();
      setMap(null);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  // Gestures follow `interactive`.
  useEffect(() => {
    const m = map;
    if (!m) return;
    for (const h of [m.dragging, m.scrollWheelZoom, m.touchZoom, m.doubleClickZoom, m.boxZoom, m.keyboard]) {
      if (interactive) h.enable();
      else h.disable();
    }
  }, [map, interactive]);

  // Camera fit, respecting the space sheets cover.
  useEffect(() => {
    const m = map;
    if (!m) return;
    const pts = [...markers.map((x) => x.point), ...routes.flatMap((r) => r.points)];
    if (center) {
      m.setView(center, m.getZoom() || zoom, { animate: false });
      return;
    }
    if (pts.length === 1) m.setView(pts[0]!, zoom);
    else if (pts.length > 1) {
      m.fitBounds(pts.map((p) => [p.lat, p.lng]) as Leaflet.LatLngBoundsLiteral, {
        paddingTopLeft: [(padding.left ?? 0) + 40, (padding.top ?? 0) + 40],
        paddingBottomRight: [(padding.right ?? 0) + 40, (padding.bottom ?? 0) + 40],
        maxZoom: 17,
        animate: true,
      });
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [map, fitKey, center?.lat, center?.lng]);

  const project = (p: LatLng) => {
    const m = map;
    if (!m) return null;
    const pt = m.latLngToContainerPoint([p.lat, p.lng]);
    return { x: pt.x, y: pt.y };
  };
  // `isolate`: Leaflet's panes use z-index 400–1000; keep them inside the map so sheets and drawers stay on top.
  return (
    <div className="absolute inset-0 isolate">
      <div ref={box} className={cn('sw-osm absolute inset-0 bg-canvas', dark && 'sw-osm-dark')} />
      {map && (
        <div className="pointer-events-none absolute inset-0 z-[401]">
          <svg className="absolute inset-0 h-full w-full overflow-visible">
            {routes.map((r) => {
              const pts = r.points.map(project).filter(Boolean) as { x: number; y: number }[];
              if (pts.length < 2) return null;
              return <RoutePath key={r.id + (fitKey ?? '')} d={`M${pts.map((p) => `${p.x.toFixed(1)},${p.y.toFixed(1)}`).join('L')}`} dashed={!!r.dashed} />;
            })}
            <TrafficPaths routes={routes} project={project} />
          </svg>
          {markers.map((m) =>
            m.kind === 'rider' ? (
              <GlidingPin key={m.id} m={m} project={project} />
            ) : (
              (() => {
                const xy = project(m.point);
                return xy ? <Pin key={m.id} m={m} style={{ left: xy.x, top: xy.y }} /> : null;
              })()
            ),
          )}
        </div>
      )}
    </div>
  );
}
