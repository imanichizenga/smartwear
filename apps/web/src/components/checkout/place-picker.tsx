'use client';

import { useEffect, useRef, useState } from 'react';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import type { LucideIcon } from 'lucide-react';
import { SwMap, useHasLiveMap } from '../map/sw-map';
import { ALoader } from '../ui/aloader';
import { SwButton, SwIconButton } from '../ui/button';
import { Ic, Icon } from '../ui/icons';
import { ChoiceChip, SearchBar, Skeleton, TextField } from '../ui/kit';
import { openSheet, toast } from '../ui/overlay';
import { api, ApiException } from '@/lib/api';
import { getDelivery, locate, setPoint } from '@/lib/delivery';
import { DAR, fmtDistance, toLatLng, type LatLng } from '@/lib/geo';
import { useT } from '@/lib/hooks';
import { int, list, num, obj, str, strN, type Json } from '@/lib/json';
import { getSession } from '@/lib/session';

const session = () => Array.from(crypto.getRandomValues(new Uint8Array(16)), (b) => b.toString(16).padStart(2, '0')).join('');

/**
 * "Where to?" (Maps §3) — one search box over `GET /maps/search`, ranked by the server: direct hits (pasted coordinates,
 * Plus Codes, Google Maps / WhatsApp links), saved places, where riders actually met you, recent addresses, Google
 * predictions, then a "Search for “…”" row resolved by Text Search. 150 ms debounce; the request in flight is
 * aborted when the text changes. Arrow keys move the highlight, Enter picks; hovering or highlighting a Google result
 * prefetches its Place Details with the same session token. Resolves true when a point was set.
 */
export async function showPlacePicker(): Promise<boolean> {
  const r = await openSheet<boolean>((close) => <PlaceSearch close={close} />, { expand: true });
  return r === true;
}

export const SEARCH_DEBOUNCE_MS = 150;

export function usePlaces() {
  return useQuery({ queryKey: ['me', 'places'], queryFn: () => api.get<Json>('/me/places'), enabled: getSession().signedIn });
}

/** "Google Maps" under Places results shown outside a Google map: never translated, never re-cased (Places policies). */
export function GoogleAttribution({ text }: { text: string }) {
  return (
    <p translate="no" className="t-caption notranslate px-5 pt-4 text-right font-semibold text-muted" data-testid="google-attribution">
      {text}
    </p>
  );
}

const DIRECT = new Set(['coordinates', 'link', 'plus_code']);
const OWN = new Set(['saved', 'handover', 'recent']);

// Administrative areas represent entire regions. Their centre is not a delivery address.
function isRegion(place: Json) {
  const types = Array.isArray(place.types) ? place.types : [];
  return [place.primaryType, ...types].some(type =>
    typeof type === 'string' && (type === 'country' || type.startsWith('administrative_area_level_')));
}

function PlaceSearch({ close }: { close: (v?: boolean) => void }) {
  const t = useT();
  const places = usePlaces().data;
  const live = useHasLiveMap();
  const [q, setQ] = useState('');
  const [results, setResults] = useState<Json[]>([]);
  const [textResults, setTextResults] = useState<Json[] | null>(null);
  const [attribution, setAttribution] = useState<string | null>(null);
  const [loading, setLoading] = useState(false);
  const [settled, setSettled] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [active, setActive] = useState(-1);
  const [refine, setRefine] = useState('');
  const selection = useRef(0);
  const tok = useRef(session());
  const seq = useRef(0);
  const inflight = useRef<AbortController | null>(null);
  const details = useRef(new Map<string, Promise<Json>>());

  const here = () => getDelivery().point?.point;
  const fail = (e: unknown) => setError(e instanceof ApiException && e.code === 'not_configured' ? t('checkout.setOnMap') : e instanceof ApiException ? e.message : t('common.error.body'));

  const run = async (path: string, query: Record<string, string | number | undefined>, apply: (r: Json) => void) => {
    inflight.current?.abort();
    const ctrl = new AbortController();
    inflight.current = ctrl;
    const n = ++seq.current;
    setLoading(true);
    try {
      const r = await api.get<Json>(path, query, { signal: ctrl.signal });
      if (n !== seq.current) return;
      apply(r);
      setError(null);
    } catch (e) {
      if (n === seq.current && !ctrl.signal.aborted) fail(e);
    } finally {
      if (n === seq.current) {
        setLoading(false);
        setSettled(true);
      }
    }
  };

  useEffect(() => {
    selection.current++;
    setRefine('');
    const text = q.trim();
    inflight.current?.abort();
    seq.current++;
    setTextResults(null);
    setActive(-1);
    setSettled(false);
    if (text.length < 2) {
      setResults([]);
      setLoading(false);
      setError(null);
      return;
    }
    const id = setTimeout(() => {
      const at = here();
      void run('/maps/search', { q: text, session: tok.current, lat: at?.lat, lng: at?.lng }, (r) => {
        setResults(list(r, 'items'));
        setAttribution(strN(r, 'attribution'));
      });
    }, SEARCH_DEBOUNCE_MS);
    return () => clearTimeout(id);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [q]);
  useEffect(() => () => { selection.current++; inflight.current?.abort(); }, []);

  const detailsOf = (placeId: string) => {
    let d = details.current.get(placeId);
    if (!d) {
      d = api.get<Json>(`/maps/places/${encodeURIComponent(placeId)}`, { session: tok.current });
      d.catch(() => details.current.delete(placeId));
      details.current.set(placeId, d);
    }
    return d;
  };
  const prefetch = (r: Json | undefined) => {
    if (r && !isRegion(r) && str(r, 'kind') === 'place' && !r.location) void detailsOf(str(r, 'placeId')).catch(() => undefined);
  };

  const done = (p: Parameters<typeof setPoint>[0]) => {
    setPoint(p);
    tok.current = session(); // a pick ends the search session
    close(true);
  };
  const directLabel = (r: Json) => {
    const kind = str(r, 'kind');
    if (kind === 'coordinates') return `${t('checkout.search.coordinates')} ${str(r, 'primary')}`;
    if (kind === 'link') return t('checkout.search.sharedLocation');
    return [str(r, 'primary'), str(r, 'secondary')].filter(Boolean).join(' ');
  };

  /** Maps §8: which result ended the search (1-based position in what was shown). Best effort. */
  const reportPick = (item: Json) => {
    const i = (textResults ?? results).indexOf(item);
    if (i >= 0) void api.post('/maps/search/select', { session: tok.current, position: i + 1, kind: str(item, 'kind') }).catch(() => undefined);
  };
  const pick = async (item: Json) => {
    const kind = str(item, 'kind');
    if (item.outsideTanzania === true) return;
    const attempt = ++selection.current;
    const refineArea = () => setRefine(str(item, 'primary') || q);
    if (!OWN.has(kind) && !DIRECT.has(kind) && kind !== 'query' && isRegion(item)) return refineArea();
    setRefine('');
    if (kind !== 'query') reportPick(item);
    if (kind === 'query') {
      const at = here();
      setActive(-1);
      return run('/maps/textsearch', { q: str(item, 'primary'), lat: at?.lat, lng: at?.lng }, (r) => {
        setTextResults(list(r, 'items'));
        setAttribution(strN(r, 'attribution') ?? attribution);
      });
    }
    const loc = toLatLng(item.location);
    if (loc) {
      const own = OWN.has(kind);
      return done({ point: loc, label: own ? (strN(item, 'secondary') || str(item, 'primary')) : DIRECT.has(kind) ? directLabel(item) : strN(item, 'secondary') ?? str(item, 'primary'), area: strN(item, 'area') ?? strN(item, 'primary'), landmark: strN(item, 'landmarkNote'), source: own ? 'saved' : 'search', placeId: strN(item, 'placeId') });
    }
    try {
      const d = await detailsOf(str(item, 'placeId'));
      if (attempt !== selection.current) return;
      if (isRegion(d)) return refineArea();
      const entrance = list(d, 'entrances')[0];
      // A big place (a mall, a hospital): the preferred entrance is where the rider should stop, not the centre.
      const at = entrance ? { lat: num(entrance, 'lat'), lng: num(entrance, 'lng') } : toLatLng(d.location) ?? { lat: num(d, 'lat'), lng: num(d, 'lng') };
      done({ point: at, label: strN(d, 'address') ?? strN(item, 'secondary') ?? str(item, 'primary'), area: strN(d, 'name') ?? strN(d, 'area') ?? strN(item, 'primary'), landmark: strN(d, 'landmarkHint'), source: 'search', placeId: strN(item, 'placeId') });
    } catch (e) {
      toast(e instanceof ApiException ? e.message : t('common.error.body'), { error: true });
    }
  };
  const pickSaved = (p: Json) => {
    const at = toLatLng(p.location);
    if (!at) return;
    setPoint({ point: at, label: str(p, 'address'), area: strN(p, 'area') ?? strN(p, 'label'), landmark: strN(p, 'landmarkNote'), source: 'saved' });
    close(true);
  };
  const setOnMap = async () => {
    selection.current++;
    const ok = await openSetOnMap();
    if (ok) close(true);
  };
  const searching = q.trim().length >= 2;
  const saved = list(places, 'saved');
  const recent = list(places, 'recent');
  const rows = textResults ?? results;
  const empty = searching && settled && !loading && !error && !rows.some((r) => str(r, 'kind') !== 'query');

  const onKeyDown = (e: React.KeyboardEvent) => {
    if (!searching || !rows.length) return;
    if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
      e.preventDefault();
      const next = e.key === 'ArrowDown' ? Math.min(rows.length - 1, active + 1) : Math.max(0, active - 1);
      setActive(next);
      prefetch(rows[next]);
    } else if (e.key === 'Enter' && active >= 0 && rows[active]) {
      e.preventDefault();
      void pick(rows[active]);
    }
  };

  const resultRow = (r: Json, i: number) => {
    const kind = str(r, 'kind');
    const dist = typeof r.distanceMeters === 'number' ? fmtDistance(num(r, 'distanceMeters')) : '';
    let icon: LucideIcon = Ic.mapPin;
    let title: React.ReactNode = <Highlight text={str(r, 'primary')} matches={list(r, 'matches')} />;
    let subtitle = [str(r, 'secondary'), dist].filter(Boolean).join(' · ');
    if (kind === 'saved') {
      const pk = str(r, 'placeKind');
      icon = pk === 'home' ? Ic.house : pk === 'work' ? Ic.briefcase : Ic.bookmark;
      title = pk === 'home' && str(r, 'primary') === 'Home' ? t('places.home') : pk === 'work' && str(r, 'primary') === 'Work' ? t('places.work') : str(r, 'primary');
    } else if (kind === 'handover') {
      icon = Ic.bookmarkCheck;
      title = str(r, 'primary');
      subtitle = t('checkout.search.handover');
    } else if (kind === 'recent') {
      icon = Ic.history;
      title = str(r, 'primary');
    } else if (kind === 'query') {
      icon = Ic.search;
      title = t('checkout.search.for', { q: str(r, 'primary') });
      subtitle = t('checkout.search.forHint');
    } else if (DIRECT.has(kind)) {
      const loc = toLatLng(r.location);
      icon = Ic.crosshair;
      title = kind === 'plus_code' ? str(r, 'primary') : directLabel(r);
      subtitle = r.outsideTanzania === true ? t('checkout.search.outside') : [kind === 'plus_code' ? t('checkout.search.plusCode') : '', kind !== 'coordinates' && loc ? `${loc.lat}, ${loc.lng}` : ''].filter(Boolean).join(' · ');
    }
    return (
      <Row
        key={`${kind}-${str(r, 'placeId') || str(r, 'id') || i}`}
        id={`place-opt-${i}`}
        icon={icon}
        title={title}
        subtitle={subtitle}
        active={i === active}
        disabled={r.outsideTanzania === true}
        onHover={() => prefetch(r)}
        onPress={() => pick(r)}
      />
    );
  };

  return (
    <div className="flex h-[80dvh] flex-col md:h-[70vh]">
      <div className="px-5 pt-2" onKeyDown={onKeyDown}>
        <h2 className="t-display-s mb-3">{t('checkout.deliverTo')}</h2>
        <SearchBar
          value={q}
          onChange={(e) => setQ(e.target.value)}
          placeholder={t('checkout.searchPlaces')}
          autoFocus
          role="combobox"
          aria-expanded={searching && rows.length > 0}
          aria-controls="place-results"
          aria-activedescendant={active >= 0 ? `place-opt-${active}` : undefined}
          trailing={loading ? <span className="mr-3"><ALoader size="sm" /></span> : null}
        />
        {refine && (
          <div role="status" className="t-body-s mt-3 rounded-md bg-surface p-3">
            {t('checkout.search.refineArea', { area: refine })}
            {live && <button type="button" className="mt-2 block font-semibold underline" onClick={setOnMap}>{t('checkout.setOnMap')}</button>}
          </div>
        )}
      </div>
      <div className="mt-2 min-h-0 flex-1 overflow-y-auto pb-10">
        {!searching ? (
          <>
            <Row
              icon={Ic.locateFixed}
              accent
              title={t('checkout.useCurrent')}
              onPress={async () => {
                close(true);
                const ok = await locate();
                if (!ok) toast(t('checkout.locationDenied'), { error: true });
              }}
            />
            {live && <Row icon={Ic.mapPin} title={t('checkout.setOnMap')} subtitle={t('checkout.moveMap')} onPress={setOnMap} />}
            {saved.length > 0 && <p className="t-label px-5 pb-2 pt-6 text-muted">{t('checkout.savedPlaces')}</p>}
            {saved.map((p) => (
              <Row key={str(p, 'id')} icon={str(p, 'kind') === 'home' ? Ic.house : str(p, 'kind') === 'work' ? Ic.briefcase : Ic.bookmark} title={str(p, 'label') || str(p, 'address')} subtitle={str(p, 'address')} onPress={() => pickSaved(p)} />
            ))}
            {recent.length > 0 && <p className="t-label px-5 pb-2 pt-6 text-muted">{t('checkout.recent')}</p>}
            {recent.map((p, i) => (
              <Row key={i} icon={Ic.history} title={str(p, 'label') || str(p, 'area') || str(p, 'address') || t('checkout.droppedPin')} subtitle={str(p, 'landmarkNote') || str(p, 'address')} onPress={() => pickSaved(p)} />
            ))}
          </>
        ) : (
          <div id="place-results" role="listbox" aria-label={t('checkout.searchPlaces')}>
            {error && <p className="t-body-s p-5 text-muted">{error}</p>}
            {textResults && <p className="t-label px-5 pb-2 pt-4 text-muted">{t('checkout.search.results')}</p>}
            {empty && <p className="t-body-s px-5 pb-2 pt-4 text-muted">{t('checkout.search.noResults')}</p>}
            {rows.map(resultRow)}
            {live && <Row icon={Ic.mapPin} title={t('checkout.setOnMap')} subtitle={t('checkout.moveMap')} onPress={setOnMap} />}
            {attribution && rows.length > 0 && <GoogleAttribution text={attribution} />}
          </div>
        )}
      </div>
    </div>
  );
}

function Highlight({ text, matches }: { text: string; matches: Json[] }) {
  if (!matches.length) return <>{text}</>;
  const out: React.ReactNode[] = [];
  let i = 0;
  matches.forEach((m, k) => {
    const a = Math.max(0, Math.min(text.length, int(m, 'start')));
    const b = Math.max(0, Math.min(text.length, int(m, 'end')));
    if (a > i) out.push(<span key={`a${k}`} className="font-medium text-muted">{text.slice(i, a)}</span>);
    out.push(<span key={`b${k}`} className="font-bold">{text.slice(a, b)}</span>);
    i = b;
  });
  if (i < text.length) out.push(<span key="z" className="font-medium text-muted">{text.slice(i)}</span>);
  return <>{out}</>;
}

function Row({ icon, title, subtitle, onPress, onHover, accent, active, disabled, id }: { icon: LucideIcon; title: React.ReactNode; subtitle?: string; onPress: () => unknown; onHover?: () => void; accent?: boolean; active?: boolean; disabled?: boolean; id?: string }) {
  return (
    <button
      type="button"
      id={id}
      role={id ? 'option' : undefined}
      aria-selected={id ? !!active : undefined}
      aria-disabled={disabled || undefined}
      onClick={() => void onPress()}
      onMouseEnter={onHover}
      onFocus={onHover}
      className={`flex w-full items-center gap-4 px-5 py-3 text-left hover:bg-[color-mix(in_srgb,var(--sw-ink)_3%,transparent)] ${active ? 'bg-[color-mix(in_srgb,var(--sw-ink)_5%,transparent)]' : ''} ${disabled ? 'opacity-50' : ''}`}
    >
      <span className="flex size-10 shrink-0 items-center justify-center rounded-full" style={{ background: accent ? 'var(--sw-accent-soft)' : 'color-mix(in srgb, var(--sw-ink) 5%, transparent)' }}>
        <Icon icon={icon} size={18} />
      </span>
      <span className="min-w-0 flex-1">
        <span className="t-title-s block truncate">{title}</span>
        {subtitle && <span className="t-caption block truncate text-muted">{subtitle}</span>}
      </span>
    </button>
  );
}

/* ================================================================== set on map */

export async function openSetOnMap(): Promise<boolean> {
  const r = await openSheet<boolean>((close) => <SetOnMap close={close} />, { wide: true, expand: true });
  return r === true;
}

/** Fixed centre pin over a draggable map; the address updates when the map settles. Optional Home/Work save. */
function SetOnMap({ close }: { close: (v?: boolean) => void }) {
  const t = useT();
  const qc = useQueryClient();
  const startRef = useRef<LatLng>(getDelivery().point?.point ?? DAR);
  const [at, setAt] = useState<LatLng>(startRef.current);
  const [moving, setMoving] = useState(false);
  const [resolving, setResolving] = useState(false);
  const [place, setPlace] = useState<{ label: string | null; area: string | null }>({ label: null, area: null });
  const [landmark, setLandmark] = useState(getDelivery().point?.landmark ?? '');
  const [saveAs, setSaveAs] = useState<string | null>(null);
  /** "You're near …" (Maps §3, Nearby Search): named places within 150 m of the pin; a tap writes the landmark note. */
  const [nearby, setNearby] = useState<Json[]>([]);
  /** Maps §4 (Roads API): the pin is inside a block — the nearest road point, offered and never applied silently. */
  const [road, setRoad] = useState<{ p: LatLng; m: number } | null>(null);
  const seq = useRef(0);

  const resolve = async (p: LatLng) => {
    const n = ++seq.current;
    setResolving(true);
    setMoving(false);
    try {
      const r = await api.get<Json>('/maps/reverse', { lat: p.lat, lng: p.lng });
      if (n === seq.current) setPlace({ label: strN(r, 'address'), area: strN(r, 'area') });
      api.get<Json>('/maps/nearby', { lat: p.lat, lng: p.lng }).then(
        (nb) => n === seq.current && setNearby(list(nb, 'items').slice(0, 3)),
        () => n === seq.current && setNearby([]),
      );
      api.get<Json>('/maps/nearest-road', { lat: p.lat, lng: p.lng }).then(
        (nr) => {
          if (n !== seq.current) return;
          const to = toLatLng(obj(nr, 'location'));
          setRoad(nr.suggest && to ? { p: to, m: int(nr, 'distanceMeters') } : null);
        },
        () => n === seq.current && setRoad(null),
      );
    } catch {
      if (n === seq.current) setPlace({ label: null, area: null });
    } finally {
      if (n === seq.current) setResolving(false);
    }
  };
  useEffect(() => {
    void resolve(startRef.current);
  }, []);

  const confirm = async () => {
    const lm = landmark.trim() || null;
    setPoint({ point: at, label: place.label, area: place.area, landmark: lm, source: 'map' });
    if (saveAs) {
      try {
        await api.post('/me/places', { kind: saveAs, lat: at.lat, lng: at.lng, address: place.label ?? 'Pinned location', area: place.area, landmarkNote: lm });
        void qc.invalidateQueries({ queryKey: ['me', 'places'] });
      } catch {
        /* saving is a convenience; the order still uses the pin */
      }
    }
    close(true);
  };

  return (
    <div className="flex flex-col">
      <div className="relative h-[46dvh] min-h-[280px] md:h-[420px]">
        <SwMap center={startRef.current} zoom={17} onMoveStart={() => setMoving(true)} onCameraIdle={(p) => { setAt(p); void resolve(p); }} />
        <div className="pointer-events-none absolute inset-0 flex items-center justify-center">
          <div className="flex flex-col items-center" style={{ marginTop: -22 }}>
            <div className="flex flex-col items-center transition-transform duration-[220ms]" style={{ transform: moving ? 'translateY(-10px)' : 'none', transitionTimingFunction: moving ? 'var(--sw-ease-atelier)' : 'cubic-bezier(0.34,1.56,0.64,1)' }}>
              <span className="block size-[26px] rounded-full" style={{ background: 'var(--sw-map-client)', border: '4px solid var(--sw-map-ring)', boxShadow: '0 4px 10px rgba(0,0,0,.3)' }} />
              <span className="block h-[18px] w-[2.5px]" style={{ background: 'var(--sw-map-client)' }} />
            </div>
            <span className="block h-1 rounded transition-all duration-[220ms]" style={{ width: moving ? 14 : 8, background: `color-mix(in srgb, var(--sw-ink) ${moving ? 15 : 30}%, transparent)` }} />
          </div>
        </div>
        <div className="absolute left-4 top-4">
          <SwIconButton icon={Ic.locateFixed} filled label={t('checkout.useCurrent')} onPress={async () => {
            if (await locate()) {
              const p = getDelivery().point?.point;
              if (p) {
                startRef.current = { ...p };
                setAt(p);
                void resolve(p);
              }
            }
          }} />
        </div>
      </div>
      <div className="px-5 pb-5 pt-5">
        <p className="t-label text-muted">{t('checkout.moveMap')}</p>
        <div className="mt-2 h-[52px]">
          {moving || resolving ? (
            <Skeleton w={220} h={18} className="mt-2" />
          ) : (
            <div>
              <p className="t-title-l truncate">{place.area ?? place.label ?? t('checkout.currentLocation')}</p>
              {place.label && place.area && <p className="t-caption truncate text-muted">{place.label}</p>}
            </div>
          )}
        </div>
        {nearby.length > 0 && !moving && (
          <div className="mt-3 flex flex-wrap items-center gap-2" data-testid="nearby-chips">
            <span className="t-caption mr-1 text-muted">{t('checkout.nearby')}</span>
            {nearby.map((p) => (
              <ChoiceChip key={str(p, 'placeId')} label={str(p, 'primary')} leading={<Icon icon={Ic.flower2} size={14} />} selected={false} onPress={() => setLandmark(t('checkout.nearbyNote', { x: str(p, 'primary') }))} />
            ))}
          </div>
        )}
        {road && !moving && (
          <div className="mt-3" data-testid="nearest-road">
            <ChoiceChip label={t('checkout.nearestRoad', { meters: road.m })} leading={<Icon icon={Ic.route} size={14} />} selected={false} onPress={() => {
              startRef.current = { ...road.p };
              setAt(road.p);
              setRoad(null);
              void resolve(road.p);
            }} />
          </div>
        )}
        <TextField value={landmark} onChange={(e) => setLandmark(e.target.value)} placeholder={t('checkout.landmarkPlaceholder')} leadingIcon={Ic.flower2} maxLength={120} className="mt-3" />
        <div className="mt-3 flex flex-wrap items-center gap-2">
          <span className="t-caption mr-1 text-muted">{t('checkout.saveAs')}</span>
          <ChoiceChip label={t('places.home')} leading={<Icon icon={Ic.house} size={14} />} selected={saveAs === 'home'} onPress={() => setSaveAs(saveAs === 'home' ? null : 'home')} />
          <ChoiceChip label={t('places.work')} leading={<Icon icon={Ic.briefcase} size={14} />} selected={saveAs === 'work'} onPress={() => setSaveAs(saveAs === 'work' ? null : 'work')} />
        </div>
        <div className="mt-4">
          <SwButton label={t('checkout.confirmLocation')} icon={Ic.check} large expand onPress={moving ? null : confirm} />
        </div>
      </div>
    </div>
  );
}
