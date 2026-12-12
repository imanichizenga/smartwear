'use client';

import 'leaflet/dist/leaflet.css';
import { useEffect, useRef, useState } from 'react';
import type * as Leaflet from 'leaflet';
import { Minus, Plus, Scan } from 'lucide-react';
import { boundsOf, type LatLng } from '@/lib/geo';
import { reportAdminMapLoad } from './map-telemetry';
import { ClusteredPins, DAR, LabelLayer, padOf, toPath, TrafficSvg, type LiveMapProps } from './live-map';
import { clusterPoints, HeatCanvas, heatRadiusPx } from './map-layers';

/**
 * Development fallback while maps.provider = "simulation" (non-production builds only — OSM tile usage policy):
 * OpenStreetMap streets toned to the brand silver/dark styles, with the exact same zones, routes and live pins as
 * the Google and plan renderers drawn through Leaflet's projection.
 */
export function OsmLiveMap({ markers, routes = [], zones = [], fitKey, fitTo, padding, labels = [], follow, onUserPan, onMapClick, center = DAR, dark, cluster, heat }: LiveMapProps & { dark: boolean }) {
  const pad4 = padOf(padding);
  const panned = useRef(onUserPan);
  useEffect(() => {
    panned.current = onUserPan;
  }, [onUserPan]);
  const box = useRef<HTMLDivElement>(null);
  // The map lives in state (not a ref) so overlays can project through it during render.
  const [map, setMap] = useState<Leaflet.Map | null>(null);
  const [, setFrame] = useState(0);
  const click = useRef(onMapClick);
  useEffect(() => {
    click.current = onMapClick;
  }, [onMapClick]);

  useEffect(() => {
    let cancelled = false;
    let m: Leaflet.Map | null = null;
    void import('leaflet').then((L) => {
      if (cancelled || !box.current) return;
      m = L.map(box.current, { zoomControl: false, center, zoom: 13, zoomSnap: 0.25 });
      m.attributionControl.setPrefix(false);
      const tiles = L.tileLayer('https://tile.openstreetmap.org/{z}/{x}/{y}.png', { maxZoom: 19, attribution: '© <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a> contributors', crossOrigin: true });
      tiles.once('load', () => reportAdminMapLoad('ready', 'leaflet'));
      tiles.once('tileerror', () => reportAdminMapLoad('failed', 'leaflet', 'OpenStreetMap tiles could not be loaded'));
      tiles.addTo(m);
      m.on('move zoom resize viewreset', () => setFrame((n) => n + 1));
      m.on('click', (e: Leaflet.LeafletMouseEvent) => click.current?.({ lat: e.latlng.lat, lng: e.latlng.lng }));
      m.on('dragstart', () => panned.current?.());
      setMap(m);
    });
    return () => {
      cancelled = true;
      m?.remove();
      setMap(null);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  const fit = () => {
    const m = map;
    if (!m) return;
    const pts = fitTo?.length ? fitTo : [...markers.map((x) => x.position), ...routes.flatMap((r) => toPath(r.path)), ...zones.flatMap((z) => z.polygon.map(([lng, lat]) => ({ lat, lng })))];
    const b = boundsOf(pts);
    if (!b) return;
    if (pts.length === 1) m.setView(pts[0]!, 15);
    else m.fitBounds([[b.s, b.w], [b.n, b.e]], { paddingTopLeft: [pad4.left + 64, pad4.top + 64], paddingBottomRight: [pad4.right + 64, pad4.bottom + 64], maxZoom: 16 });
  };
  useEffect(fit, [map, fitKey]); // eslint-disable-line react-hooks/exhaustive-deps
  // Follow mode: keep the point centred in the area not covered by panels.
  const followKey = follow ? `${follow.lat.toFixed(6)},${follow.lng.toFixed(6)}` : '';
  useEffect(() => {
    if (!map || !follow) return;
    const z = Math.max(map.getZoom(), 15);
    const pt = map.project([follow.lat, follow.lng], z).add([(pad4.right - pad4.left) / 2, (pad4.bottom - pad4.top) / 2]);
    map.setView(map.unproject(pt, z), z, { animate: true });
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [map, followKey]);

  const project = (p: LatLng) => {
    const pt = map!.latLngToContainerPoint([p.lat, p.lng]);
    return { x: pt.x, y: pt.y };
  };
  // `isolate`: Leaflet's panes use z-index 400–1000; keep them inside the map so drawers and popovers stay on top.
  return (
    <div className="absolute inset-0 isolate">
      <div ref={box} className={`sw-osm absolute inset-0 bg-canvas ${dark ? 'sw-osm-dark' : ''}`} />
      {map && (
        <>
          {heat && (
            <div className="pointer-events-none absolute inset-0 z-[401]">
              <HeatCanvas points={heat} project={project} width={map.getSize().x} height={map.getSize().y} radiusPx={heatRadiusPx(map.getZoom())} frame={`${map.getCenter().lat},${map.getCenter().lng},${map.getZoom()}`} />
            </div>
          )}
          <svg className="pointer-events-none absolute inset-0 z-[401] h-full w-full" aria-hidden>
            {zones.map((z) => (
              <polygon key={z.id} points={z.polygon.map(([lng, lat]) => { const p = project({ lat, lng }); return `${p.x},${p.y}`; }).join(' ')} fill={z.color} fillOpacity={0.08} stroke={z.color} strokeOpacity={0.7} strokeWidth={1.5} strokeDasharray="5 4" />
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
                  <path d={d} fill="none" stroke={r.tone === 'secondary' ? 'var(--sw-map-route-secondary)' : 'var(--sw-map-route)'} strokeWidth={4} strokeLinecap="round" strokeLinejoin="round" />
                  {r.tone !== 'secondary' && <TrafficSvg pts={pts} traffic={r.traffic} width={4} />}
                </g>
              );
            })}
          </svg>
          <div className="pointer-events-none absolute inset-0 z-[402] [&>*]:pointer-events-auto">
            <ClusteredPins markers={markers} cluster={!!cluster} project={project} zoom={map.getZoom()} unproject={(x, y) => { const ll = map.containerPointToLatLng([x, y]); return { lat: ll.lat, lng: ll.lng }; }} onZoom={(c) => {
              const b = boundsOf(clusterPoints(c));
              if (b) map.fitBounds([[b.s, b.w], [b.n, b.e]], { padding: [80, 80], maxZoom: 17 });
            }} />
            <LabelLayer labels={labels} project={project} zoom={map.getZoom()} size={{ w: map.getSize().x, h: map.getSize().y }} />
          </div>
          <div style={{ right: pad4.right + 12 }} className="absolute bottom-8 z-[403] flex transition-[right] duration-300 flex-col overflow-hidden rounded-sm border border-hairline bg-surface shadow-floating">
            <button type="button" aria-label="Zoom in" onClick={() => map.zoomIn()} className="flex size-9 items-center justify-center hover:bg-ink/5"><Plus className="size-4" strokeWidth={1.5} /></button>
            <button type="button" aria-label="Zoom out" onClick={() => map.zoomOut()} className="flex size-9 items-center justify-center border-t border-hairline hover:bg-ink/5"><Minus className="size-4" strokeWidth={1.5} /></button>
            <button type="button" aria-label="Fit everything" onClick={fit} className="flex size-9 items-center justify-center border-t border-hairline hover:bg-ink/5"><Scan className="size-4" strokeWidth={1.5} /></button>
          </div>
        </>
      )}
    </div>
  );
}
