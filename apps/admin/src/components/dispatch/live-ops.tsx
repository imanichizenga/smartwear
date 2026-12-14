'use client';

import { useCallback, useEffect, useMemo, useRef, useState, useSyncExternalStore } from 'react';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { AnimatePresence, motion } from 'motion/react';
import { AlertTriangle, Bell, BellOff, Bike, CheckCircle2, Clock, Crosshair, GripVertical, History, MapPin, Package, Radar, X } from 'lucide-react';
import { toast } from 'sonner';
import { LoaderA } from '@/components/brand/LoaderA';
import { LiveMap, type MapLabel, type MapMarker, type MapRoute } from '@/components/maps/live-map';
import type { HeatPoint } from '@/components/maps/map-layers';
import { MapLegend } from '@/components/maps/markers';
import { AppLink } from '@/components/ui/app-link';
import { Button } from '@/components/ui/button';
import { Select } from '@/components/ui/field';
import { Chip, EmptyState, Skeleton } from '@/components/ui/primitives';
import { api, ApiError } from '@/lib/api';
import { useCan } from '@/lib/admin-context';
import { cn } from '@/lib/cn';
import { fmtMoney } from '@/lib/format';
import { decodePolyline, fmtDistance, fmtEta, type LatLng } from '@/lib/geo';
import { playChime, PROBLEM_LABEL, PROBLEM_ORDER, problemsOf, routeMidpoint, type Problem } from '@/lib/live-ops';
import { jobLabel, jobTone, presenceLabel, presenceState, VEHICLES, type DispatchBoard, type DispatchJob, type FinishedJob, type JobReplay, type RiderAdmin } from '@/lib/ops';
import { useRealtime, type RealtimeEvent } from '@/lib/realtime';
import { minutesSince, useNow } from '@/lib/use-now';
import { OrderChat } from '@/components/chat/order-chat';
import { LiveDrawer, RiderDetail, type DrawerTab } from './live-drawer';
import { ReplayBar, useReplay } from './replay';

type Queue = 'assign' | 'progress' | 'problems' | 'riders' | 'done';
const WAITING = new Set(['SEARCHING', 'OFFERED', 'NO_RIDER']);
const DRAWER_W = 440;
const MUTE_KEY = 'sw.liveops.muted';
const muteListeners = new Set<() => void>();
const muteStore = {
  subscribe: (fn: () => void) => {
    muteListeners.add(fn);
    return () => muteListeners.delete(fn);
  },
  get: () => localStorage.getItem(MUTE_KEY) === '1',
  set: (v: boolean) => {
    localStorage.setItem(MUTE_KEY, v ? '1' : '0');
    muteListeners.forEach((fn) => fn());
  },
};

/**
 * Admin → Live Operations (M5). A full-screen map of every store, online rider and active route, each route with
 * an order label ("RJ-1042 · 6 min"); queues To assign / In progress / Problems with sound alerts; a right drawer
 * (Order / Client / Rider) from a label, a client or a rider; follow mode; replay of today's finished jobs; store and
 * zone filters. Live from the `dispatch` room — a (re)connect takes a full snapshot, nothing polls.
 */
export function LiveOps({ initial, currency }: { initial: DispatchBoard; currency: string }) {
  const qc = useQueryClient();
  const canAssign = useCan('dispatch.assign');
  const now = useNow(10_000);
  const { data = initial, refetch } = useQuery({ queryKey: ['dispatch'], queryFn: () => api<DispatchBoard>('/admin/dispatch'), initialData: initial, staleTime: 5_000 });
  const [queue, setQueue] = useState<Queue>('assign');
  const [zone, setZone] = useState('');
  const [storeId, setStoreId] = useState('');
  // Maps §6: demand heatmap (where orders went over the last two weeks), fetched only while it is shown.
  const [heatOn, setHeatOn] = useState(false);
  const heat = useQuery({ queryKey: ['dispatch', 'heatmap', storeId], queryFn: () => api<{ points: HeatPoint[]; orders: number }>('/admin/dispatch/heatmap', { query: { days: 14, storeId: storeId || undefined } }), enabled: heatOn, staleTime: 5 * 60_000 });
  const [selJob, setSelJob] = useState<string | null>(null);
  const [selRider, setSelRider] = useState<string | null>(null);
  const [tab, setTab] = useState<DrawerTab>('order');
  const [follow, setFollow] = useState<string | null>(null);
  const [replayId, setReplayId] = useState<string | null>(null);
  const [dragging, setDragging] = useState<string | null>(null);
  const muted = useSyncExternalStore(muteStore.subscribe, muteStore.get, () => false);
  const mutedRef = useRef(muted);
  useEffect(() => {
    mutedRef.current = muted;
  }, [muted]);
  const chime = useCallback((k: 'new' | 'problem') => !mutedRef.current && playChime(k), []);

  const status = useRealtime(
    ['dispatch'],
    (e: RealtimeEvent) => {
      if (e.type === 'rider.location') {
        qc.setQueryData<DispatchBoard>(['dispatch'], (b) =>
          b && { ...b, riders: b.riders.map((r) => (r.id === e.riderId ? { ...r, location: { lat: e.lat as number, lng: e.lng as number, heading: (e.heading as number | null) ?? r.location?.heading ?? null, speed: (e.speed as number | null) ?? null, battery: (e.battery as number | null | undefined) ?? r.location?.battery ?? null, at: e.at as string } } : r)) },
        );
        return;
      }
      if (e.type === 'rider.presence') {
        qc.setQueryData<DispatchBoard>(['dispatch'], (b) => b && { ...b, riders: b.riders.map((r) => (r.id === e.riderId ? { ...r, presence: e.presence as RiderAdmin['presence'] } : r)) });
        if (e.presence !== 'OFFLINE' && !data.riders.some((r) => r.id === e.riderId)) void refetch();
        return;
      }
      if (e.type === 'job.no_rider' || e.type === 'job.stuck') {
        toast.warning(`Order ${String(e.number ?? '')} needs a rider`, { description: e.type === 'job.stuck' ? 'It has been waiting longer than the SLA.' : 'No rider accepted. Assign one or retry.', duration: 10_000 });
        chime('problem');
      }
      if (e.type === 'job.created') {
        toast(`New order ${String(e.number ?? '')}`, { description: 'Added to To assign.' });
        chime('new');
      }
      if (typeof e.jobId === 'string') void qc.invalidateQueries({ queryKey: ['live-job', e.jobId] });
      void refetch();
    },
    // No polling: a (re)connect takes a full snapshot instead.
    { onOpen: () => void refetch() },
  );

  const inZone = (p: { lat: number; lng: number }) => {
    if (!zone) return true;
    const z = data.zones.find((x) => x.id === zone);
    return z ? pointInPolygon(p, z.polygon) : true;
  };
  const riderById = useMemo(() => new Map(data.riders.map((r) => [r.id, r])), [data.riders]);
  // Problems are re-evaluated every 10 s (stuck / silent riders appear without a server event).
  const problems = useMemo(() => {
    const m = new Map<string, Problem[]>();
    for (const j of data.jobs) {
      const local = problemsOf(j, j.rider ? riderById.get(j.rider.id) : undefined, now, data.problemSettings);
      const all = new Set<Problem>([...(j.problems ?? []), ...local]);
      m.set(j.jobId, PROBLEM_ORDER.filter((p) => all.has(p)));
    }
    return m;
  }, [data, riderById, now]);
  const jobs = data.jobs.filter((j) => inZone(j.dropoff) && (!storeId || j.store.id === storeId));
  const toAssign = jobs.filter((j) => WAITING.has(j.status)).sort((a, b) => slaRank(b) - slaRank(a) || a.placedAt.localeCompare(b.placedAt));
  const inProgress = jobs.filter((j) => !WAITING.has(j.status));
  const withProblems = jobs.filter((j) => (problems.get(j.jobId)?.length ?? 0) > 0);
  const riders = data.riders.filter((r) => (!r.location || inZone(r.location)) && (!storeId || (r.stores ?? []).some((s) => s.id === storeId) || r.homeStore?.id === storeId || data.jobs.some((j) => j.rider?.id === r.id && j.store.id === storeId) || !(r.stores?.length || r.homeStore)));
  const job = data.jobs.find((j) => j.jobId === selJob) ?? null;
  const rider = data.riders.find((r) => r.id === selRider) ?? null;
  const followed = follow ? riderById.get(follow) ?? null : null;

  // A new problem (count goes up) rings once.
  const problemCount = withProblems.length;
  const lastProblems = useRef(problemCount);
  useEffect(() => {
    if (problemCount > lastProblems.current) chime('problem');
    lastProblems.current = problemCount;
  }, [problemCount, chime]);

  const finished = useQuery({ queryKey: ['live-finished'], queryFn: () => api<{ items: FinishedJob[] }>('/admin/dispatch/finished'), enabled: queue === 'done', staleTime: 30_000 });
  const replayData = useQuery({ queryKey: ['live-replay', replayId], queryFn: () => api<JobReplay>(`/admin/dispatch/jobs/${replayId}/replay`), enabled: !!replayId, staleTime: Infinity });
  const replay = useReplay(replayData.data);

  const openJob = (id: string, t: DrawerTab = 'order') => {
    setSelJob(id);
    setSelRider(null);
    setReplayId(null);
    setTab(t);
  };
  const openRider = (r: RiderAdmin) => {
    const current = data.jobs.find((j) => j.rider?.id === r.id);
    if (current) openJob(current.jobId, 'rider');
    else {
      setSelRider(r.id);
      setSelJob(null);
      setReplayId(null);
    }
  };
  const closeDrawer = () => {
    setSelJob(null);
    setSelRider(null);
  };

  const assign = async (j: DispatchJob, riderId: string) => {
    try {
      await api(`/admin/orders/${j.orderId}/actions`, { body: { action: 'assign', riderId } });
      const r = data.riders.find((x) => x.id === riderId);
      toast.success(`${j.number} assigned to ${r?.name ?? 'rider'}`, { description: 'They have been notified in the Rider app.' });
      openJob(j.jobId);
      await refetch();
      await qc.invalidateQueries({ queryKey: ['live-job', j.jobId] });
    } catch (e) {
      toast.error(e instanceof ApiError ? e.message : 'Could not assign');
    }
  };
  const auto = async (j: DispatchJob) => {
    try {
      const r = await api<{ offered?: number; riderId?: string; pending?: boolean; restarted?: boolean }>(`/admin/dispatch/jobs/${j.jobId}/auto`, { method: 'POST' });
      toast.success(r.pending ? 'An offer is already out' : r.restarted ? 'Searching again' : r.riderId ? 'Assigned to the nearest rider' : 'Offer sent to the nearest riders');
      await refetch();
      await qc.invalidateQueries({ queryKey: ['live-job', j.jobId] });
    } catch (e) {
      toast.error(e instanceof ApiError ? e.message : 'Auto-assign failed');
    }
  };

  /* ---------------------------------------------------------------- map content */
  const pathOf = (j: DispatchJob): { path: LatLng[]; dashed: boolean; traffic?: DispatchJob['routeTraffic'] } => {
    const r = j.rider ? riderById.get(j.rider.id) : undefined;
    const store = j.store.location ?? data.stores.find((s) => s.id === j.store.id)?.location;
    if (j.route) return { path: decodePolyline(j.route), dashed: false, traffic: j.routeTraffic };
    if (r?.location && j.rider) {
      const toStore = ['ACCEPTED', 'STARTED', 'AT_STORE'].includes(j.status);
      const target = toStore ? store : j.dropoff;
      if (target) return { path: [r.location, target], dashed: true };
    }
    return { path: store ? [store, j.dropoff] : [j.dropoff], dashed: true };
  };

  const live = !replayId;
  const markers: MapMarker[] = useMemo(() => {
    if (!live) return [];
    const focusStore = job?.store.id;
    const ms: MapMarker[] = data.stores
      .filter((s) => !storeId || s.id === storeId)
      .map((s) => ({ id: `s-${s.id}`, kind: 'store', position: s.location, label: s.name, dimmed: !!focusStore && focusStore !== s.id }));
    for (const j of jobs) {
      ms.push({ id: `j-${j.jobId}`, kind: 'client', position: j.dropoff, selected: selJob === j.jobId, dimmed: !!selJob && selJob !== j.jobId, onClick: () => openJob(j.jobId, 'client') });
    }
    for (const r of riders) {
      if (!r.location) continue;
      const route = data.jobs.find((x) => x.rider?.id === r.id && x.route)?.route;
      ms.push({
        id: `r-${r.id}`, kind: 'rider', position: r.location, heading: r.location.heading, track: route ? decodePolyline(route) : null, state: presenceState(r.presence),
        label: selRider === r.id || follow === r.id || dragging ? r.name.split(' ')[0] : undefined,
        selected: selRider === r.id || follow === r.id || (!!job && job.rider?.id === r.id), dropTarget: !!dragging && r.presence === 'IDLE', onClick: () => openRider(r),
        onDrop: canAssign ? (orderId) => { const j = data.jobs.find((x) => x.orderId === orderId); if (j) void assign(j, r.id); } : undefined,
      });
    }
    return ms;
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [data, zone, storeId, selJob, selRider, follow, dragging, live]);

  const routes: MapRoute[] = [];
  const labels: MapLabel[] = [];
  if (live) {
    for (const j of jobs) {
      const { path, dashed, traffic } = pathOf(j);
      const sel = selJob === j.jobId;
      if (path.length > 1) routes.push({ id: `rt-${j.jobId}`, path, dashed: dashed || (!!selJob && !sel), tone: !!selJob && !sel ? 'secondary' : 'primary', traffic });
      const mid = routeMidpoint(path);
      if (!mid) continue;
      const pr = problems.get(j.jobId) ?? [];
      const eta = WAITING.has(j.status) ? jobLabel(j.status, data.mode) : j.status === 'ARRIVED' ? 'Arrived' : j.etaSeconds != null ? fmtEta(j.etaSeconds) : jobLabel(j.status, data.mode);
      labels.push({
        id: `lb-${j.jobId}`, position: mid, text: `#${j.number} · ${eta}`, selected: sel, priority: pr.length ? 50 : WAITING.has(j.status) ? 20 : 10,
        tone: pr.length ? 'danger' : WAITING.has(j.status) ? 'warning' : !!selJob && !sel ? 'muted' : 'ink', onClick: () => openJob(j.jobId),
      });
    }
  } else if (replayData.data) {
    const d = replayData.data;
    // Maps §4: a finished trip shows its road-snapped path (Roads API) instead of the raw GPS zig-zag.
    routes.push({ id: 'rp-all', path: d.snapped || (d.points.length > 1 ? d.points : [d.store.location, d.dropoff]), dashed: true });
    if (replay.travelled.length > 1) routes.push({ id: 'rp-done', path: replay.travelled });
  }
  const replayMarkers: MapMarker[] = replayData.data
    ? [
        { id: 'rp-store', kind: 'store', position: replayData.data.store.location, label: replayData.data.store.name },
        { id: 'rp-client', kind: 'client', position: replayData.data.dropoff },
        ...(replay.at ? [{ id: 'rp-rider', kind: 'rider' as const, position: replay.at.pos, heading: replay.at.heading, state: 'en_route' as const }] : []),
      ]
    : [];

  const drawerOpen = !!(job || rider);
  const fitTo = job ? [job.store.location ?? data.stores.find((s) => s.id === job.store.id)?.location, job.dropoff, ...(job.rider ? [riderById.get(job.rider.id)?.location] : [])].filter(Boolean) as LatLng[] : replayData.data ? [replayData.data.store.location, replayData.data.dropoff, ...replayData.data.points] : null;
  const fitKey = job ? `job-${job.jobId}` : replayId ? `replay-${replayId}-${replayData.data ? 1 : 0}` : `${zone}|${storeId}|${data.stores.length}`;
  const problemTone = withProblems.length ? 'danger' : undefined;

  return (
    <div className="relative flex h-[calc(100dvh-64px)] min-h-[560px] flex-col lg:flex-row">
      {/* ---------------------------------------------------------- queues */}
      <aside className="order-2 flex min-h-0 w-full flex-1 flex-col border-hairline bg-surface lg:order-1 lg:w-[380px] lg:flex-none lg:border-r">
        <div className="border-b border-hairline px-5 pb-3 pt-5">
          <div className="flex items-center justify-between gap-3">
            <div>
              <div className="label-caps text-muted">Control room</div>
              <h1 className="mt-1 text-[28px] leading-9">Live operations</h1>
            </div>
            <div className="flex items-center gap-1.5">
              <Button
                variant="ghost"
                size="icon-sm"
                aria-label={muted ? 'Turn alert sounds on' : 'Mute alert sounds'}
                aria-pressed={!muted}
                onClick={() => {
                  muteStore.set(!muted);
                  if (muted) playChime('new');
                }}
                icon={muted ? <BellOff strokeWidth={1.5} /> : <Bell strokeWidth={1.5} />}
              />
              <LiveBadge status={status} />
            </div>
          </div>
          <div className="mt-4 grid grid-cols-3 gap-2" role="tablist" aria-label="Queues">
            <QueueTile label={data.mode === 'manual' ? 'To assign' : 'Waiting'} value={toAssign.length} active={queue === 'assign'} onClick={() => setQueue('assign')} tone={toAssign.some((j) => j.sla.level === 'danger') ? 'danger' : toAssign.length ? 'warning' : undefined} />
            <QueueTile label="In progress" value={inProgress.length} active={queue === 'progress'} onClick={() => setQueue('progress')} />
            <QueueTile label="Problems" value={withProblems.length} active={queue === 'problems'} onClick={() => setQueue('problems')} tone={problemTone} />
          </div>
          <div className="mt-2 flex gap-1" role="tablist" aria-label="More">
            <SubTab active={queue === 'riders'} onClick={() => setQueue('riders')} icon={<Bike className="size-3.5" strokeWidth={1.5} />}>Riders {riders.length}</SubTab>
            <SubTab active={queue === 'done'} onClick={() => setQueue('done')} icon={<History className="size-3.5" strokeWidth={1.5} />}>Done today</SubTab>
          </div>
          <div className="mt-2 grid grid-cols-2 gap-2">
            <Select value={storeId} onChange={(e) => setStoreId(e.target.value)} aria-label="Filter by store">
              <option value="">All stores</option>
              {data.stores.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}
            </Select>
            <Select value={zone} onChange={(e) => setZone(e.target.value)} aria-label="Filter by zone" disabled={data.zones.length === 0}>
              <option value="">All zones</option>
              {data.zones.map((z) => <option key={z.id} value={z.id}>{z.name}</option>)}
            </Select>
          </div>
        </div>
        <div className="min-h-0 flex-1 overflow-y-auto" role="tabpanel">
          <AnimatePresence initial={false} mode="popLayout">
            {(queue === 'assign' || queue === 'progress' || queue === 'problems') &&
              (queue === 'assign' ? toAssign : queue === 'progress' ? inProgress : withProblems).map((j) => (
                <motion.div key={j.jobId} layout initial={{ opacity: 0, x: -12 }} animate={{ opacity: 1, x: 0 }} exit={{ opacity: 0, height: 0 }} transition={{ type: 'spring', damping: 30, stiffness: 340 }}>
                  <JobCard
                    j={j}
                    mode={data.mode}
                    now={now}
                    currency={currency}
                    problems={problems.get(j.jobId) ?? []}
                    selected={selJob === j.jobId}
                    draggable={canAssign && WAITING.has(j.status)}
                    onDragStart={() => setDragging(j.orderId)}
                    onDragEnd={() => setDragging(null)}
                    onSelect={() => openJob(j.jobId)}
                  />
                </motion.div>
              ))}
            {queue === 'riders' &&
              riders.map((r) => (
                <motion.div key={r.id} layout initial={{ opacity: 0 }} animate={{ opacity: 1 }} exit={{ opacity: 0 }}>
                  <RiderRow r={r} selected={selRider === r.id || follow === r.id} drop={dragging && r.presence === 'IDLE' ? (oid) => { const j = data.jobs.find((x) => x.orderId === oid); if (j) void assign(j, r.id); } : undefined} onSelect={() => openRider(r)} />
                </motion.div>
              ))}
          </AnimatePresence>
          {queue === 'done' && <FinishedList q={finished} selected={replayId} onPick={(id) => { closeDrawer(); setFollow(null); setReplayId(id); }} />}
          {queue === 'assign' && toAssign.length === 0 && <EmptyState icon={<Radar />} title={data.mode === 'manual' ? 'Nothing to assign' : 'Queue is clear'} body={data.mode === 'manual' ? 'New orders wait here for you to assign a rider — drag one onto a rider on the map, or open it and pick one.' : 'Every paid order has a rider. New orders appear here the moment they are confirmed.'} />}
          {queue === 'progress' && inProgress.length === 0 && <EmptyState icon={<Bike />} title="Nothing on the road" body="Deliveries in progress show up here with live ETAs." />}
          {queue === 'problems' && withProblems.length === 0 && <EmptyState icon={<CheckCircle2 />} title="No problems" body="Orders with no rider, stuck jobs, riders gone offline mid-delivery and blown ETAs land here — with a sound." />}
          {queue === 'riders' && riders.length === 0 && <EmptyState icon={<Bike />} title="No riders online" body="Riders appear when they go online in the Rider app." action={<AppLink href="/riders" className="text-sm font-semibold underline-offset-4 hover:underline">Manage riders</AppLink>} />}
        </div>
      </aside>

      {/* ---------------------------------------------------------- map */}
      <div className="relative order-1 h-[52vh] overflow-hidden lg:order-2 lg:h-auto lg:flex-1">
        <LiveMap
          className="absolute inset-0"
          markers={live ? markers : replayMarkers}
          routes={routes}
          labels={labels}
          zones={zone ? data.zones.filter((z) => z.id === zone) : data.zones}
          fitKey={fitKey}
          fitTo={fitTo}
          padding={{ right: drawerOpen ? DRAWER_W : 0, top: 56, bottom: replayId ? 120 : 0 }}
          follow={followed?.location ?? null}
          onUserPan={() => follow && setFollow(null)}
          cluster={live && !follow}
          heat={live && heatOn ? (heat.data?.points ?? null) : null}
          layers={live ? { traffic: true, heat: { on: heatOn, onChange: setHeatOn } } : undefined}
        />
        <div className="pointer-events-none absolute inset-x-3 top-3 flex items-start justify-between gap-2 transition-[right] duration-300" style={{ right: drawerOpen ? DRAWER_W + 12 : 12 }}>
          {/* With the drawer open the map is narrow: keep only the follow chip. */}
          {drawerOpen ? <span /> : <MapLegend className="pointer-events-auto" />}
          <div className="pointer-events-auto flex items-center gap-2">
            {followed && (
              <span className="sw-rise inline-flex h-8 items-center gap-2 whitespace-nowrap rounded-full bg-ink pl-3 pr-1 text-[12.5px] font-semibold text-on-ink shadow-floating">
                <Crosshair className="size-3.5" strokeWidth={1.75} /> Following {followed.name.split(' ')[0]}
                <button type="button" onClick={() => setFollow(null)} aria-label="Stop following" className="flex size-6 items-center justify-center rounded-full hover:bg-on-ink/15"><X className="size-3.5" strokeWidth={1.75} /></button>
              </span>
            )}
            {!drawerOpen && <Chip tone={data.mode === 'manual' ? 'warning' : 'neutral'} className="bg-surface shadow-floating">{data.mode === 'auto' ? 'Auto dispatch' : data.mode === 'hybrid' ? 'Hybrid dispatch' : 'Manual dispatch'}</Chip>}
          </div>
        </div>
        {dragging && (
          <div className="sw-rise pointer-events-none absolute inset-x-0 top-16 mx-auto w-fit rounded-full bg-ink px-4 py-2 text-[13px] font-semibold text-on-ink shadow-floating">Drop on a free rider to assign</div>
        )}
        {replayId && (
          <div className="absolute bottom-3 left-3 right-3 z-20 mx-auto max-w-2xl">
            {replayData.data ? <ReplayBar data={replayData.data} r={replay} onClose={() => setReplayId(null)} /> : <div className="flex h-20 items-center justify-center rounded-md border border-hairline bg-surface shadow-sheet"><LoaderA size="sm" /></div>}
          </div>
        )}
        <AnimatePresence>
          {drawerOpen && (
            <motion.div
              key="drawer"
              initial={{ x: DRAWER_W + 24 }}
              animate={{ x: 0 }}
              exit={{ x: DRAWER_W + 24 }}
              transition={{ type: 'spring', damping: 32, stiffness: 320 }}
              className="absolute inset-y-0 right-0 z-30 w-full max-w-[440px] border-l border-hairline shadow-sheet"
            >
              {job ? (
                <LiveDrawer
                  key={job.jobId}
                  jobId={job.jobId}
                  board={data}
                  tab={tab}
                  onTab={setTab}
                  onClose={closeDrawer}
                  canAssign={canAssign}
                  problems={problems.get(job.jobId) ?? []}
                  following={!!job.rider && follow === job.rider.id}
                  onFollow={setFollow}
                  onAssign={(rid) => assign(job, rid)}
                  onAuto={() => auto(job)}
                  chat={<OrderChat orderId={job.orderId} className="h-full" />}
                />
              ) : rider ? (
                <aside className="flex h-full flex-col bg-surface" aria-label="Rider details" data-testid="live-drawer">
                  <header className="flex items-center justify-between border-b border-hairline px-5 py-4">
                    <h2 className="label-caps text-muted">Rider</h2>
                    <Button variant="ghost" size="icon-sm" aria-label="Close" onClick={closeDrawer} icon={<X strokeWidth={1.5} />} />
                  </header>
                  <div className="min-h-0 flex-1 overflow-y-auto">
                    <RiderDetail r={rider} following={follow === rider.id} onFollow={setFollow} />
                    <p className="px-5 text-[13px] text-muted">{rider.presence === 'IDLE' ? 'Free for the next order — drag an order from To assign onto them.' : null}</p>
                  </div>
                </aside>
              ) : null}
            </motion.div>
          )}
        </AnimatePresence>
      </div>
    </div>
  );
}

/* ------------------------------------------------------------------ pieces */
function LiveBadge({ status }: { status: 'connecting' | 'live' | 'polling' }) {
  return (
    <span className="inline-flex h-7 items-center gap-2 rounded-full border border-hairline px-3 text-[11.5px] font-semibold text-muted" aria-live="polite" data-testid="live-status" data-status={status}>
      {status === 'connecting' ? <LoaderA size="xs" /> : <span className={cn('size-2 rounded-full', status === 'live' ? 'sw-live-dot bg-success' : 'bg-warning')} />}
      {status === 'live' ? 'Live' : status === 'polling' ? 'Reconnecting' : 'Connecting'}
    </span>
  );
}

function QueueTile({ label, value, tone, active, onClick }: { label: string; value: number; tone?: 'success' | 'warning' | 'danger'; active: boolean; onClick: () => void }) {
  return (
    <button
      type="button"
      role="tab"
      aria-selected={active}
      onClick={onClick}
      className={cn('rounded-sm px-3 py-2.5 text-left transition-[background-color,box-shadow] duration-200', active ? 'bg-surface shadow-[inset_0_0_0_1.5px_var(--sw-ink)]' : 'bg-canvas hover:bg-ink/[0.04]')}
    >
      <div className={cn('font-display text-[24px] leading-7 tabular', tone === 'danger' && 'text-danger', tone === 'warning' && 'text-warning', tone === 'success' && 'text-success')}>{value}</div>
      <div className="mt-0.5 flex items-center gap-1 text-[11px] font-semibold text-muted">
        {tone === 'danger' && value > 0 && <AlertTriangle className="size-3 text-danger" strokeWidth={2} />}
        {label}
      </div>
    </button>
  );
}

function SubTab({ active, onClick, icon, children }: { active: boolean; onClick: () => void; icon: React.ReactNode; children: React.ReactNode }) {
  return (
    <button type="button" role="tab" aria-selected={active} onClick={onClick} className={cn('inline-flex h-8 items-center gap-1.5 rounded-full px-3 text-[12.5px] font-semibold transition-colors', active ? 'bg-ink text-on-ink' : 'text-muted hover:bg-ink/5 hover:text-ink')}>
      {icon}
      {children}
    </button>
  );
}

function FinishedList({ q, selected, onPick }: { q: { data?: { items: FinishedJob[] }; isPending: boolean }; selected: string | null; onPick: (jobId: string) => void }) {
  if (q.isPending) {
    return (
      <div className="space-y-3 p-5">
        {[0, 1, 2, 3].map((i) => <Skeleton key={i} className="h-14 w-full" />)}
      </div>
    );
  }
  const items = q.data?.items ?? [];
  if (items.length === 0) return <EmptyState icon={<History />} title="Nothing finished yet today" body="Completed and cancelled deliveries appear here; pick one to replay its route." />;
  return (
    <ul data-testid="finished-list">
      {items.map((f) => (
        <li key={f.jobId}>
          <button type="button" onClick={() => onPick(f.jobId)} className={cn('flex w-full items-center gap-3 border-b border-hairline px-5 py-3.5 text-left transition-colors', selected === f.jobId ? 'bg-accent-soft/60' : 'hover:bg-ink/[0.025]')}>
            <div className="min-w-0 flex-1">
              <div className="flex items-center gap-2">
                <span className="font-semibold tabular">{f.number}</span>
                <Chip tone={jobTone(f.status)}>{jobLabel(f.status)}</Chip>
              </div>
              <div className="mt-1 truncate text-xs text-muted">
                {f.rider?.name ?? 'No rider'} · {f.minutes >= 60 ? `${Math.floor(f.minutes / 60)} h ${f.minutes % 60} min` : `${f.minutes} min`} · {fmtDistance(f.distanceMeters)}
              </div>
            </div>
            <span className="text-xs tabular text-muted" suppressHydrationWarning>{new Date(f.finishedAt).toLocaleTimeString('en-GB', { hour: '2-digit', minute: '2-digit' })}</span>
          </button>
        </li>
      ))}
    </ul>
  );
}

function slaRank(j: DispatchJob) {
  return j.sla.level === 'danger' ? 2 : j.sla.level === 'warning' ? 1 : 0;
}

function JobCard({ j, mode, now, currency, problems, selected, draggable, onSelect, onDragStart, onDragEnd }: { j: DispatchJob; mode: DispatchBoard['mode']; now: number; currency: string; problems: Problem[]; selected: boolean; draggable: boolean; onSelect: () => void; onDragStart: () => void; onDragEnd: () => void }) {
  const waited = minutesSince(j.searchingSince ?? j.placedAt, now);
  return (
    <button
      type="button"
      draggable={draggable}
      onDragStart={(e) => {
        e.dataTransfer.setData('text/plain', j.orderId);
        e.dataTransfer.effectAllowed = 'move';
        onDragStart();
      }}
      onDragEnd={onDragEnd}
      onClick={onSelect}
      className={cn(
        'group flex w-full gap-3 border-b border-hairline px-5 py-4 text-left transition-colors',
        selected ? 'bg-accent-soft/60' : 'hover:bg-ink/[0.025]',
        (j.sla.level === 'danger' || problems.length > 0) && 'shadow-[inset_3px_0_0_var(--sw-danger)]',
        j.sla.level === 'warning' && 'shadow-[inset_3px_0_0_var(--sw-warning)]',
      )}
    >
      {draggable && <GripVertical className="mt-0.5 size-4 shrink-0 text-subtle opacity-50 group-hover:opacity-100" strokeWidth={1.5} aria-hidden />}
      <div className="min-w-0 flex-1">
        <div className="flex items-center gap-2">
          <span className="font-semibold tabular">{j.number}</span>
          <Chip tone={jobTone(j.status)}>{jobLabel(j.status, mode)}</Chip>
          <span className="ml-auto text-[13px] font-semibold tabular">{fmtMoney(j.total, currency)}</span>
        </div>
        <div className="mt-1.5 flex items-center gap-1.5 truncate text-[13px] text-muted">
          <MapPin className="size-3.5 shrink-0" strokeWidth={1.5} /> {j.store.name} → {j.dropoff.area || 'Customer'}
        </div>
        <div className="mt-1 flex items-center gap-3 text-xs text-subtle">
          <span className="flex items-center gap-1"><Package className="size-3.5" strokeWidth={1.5} /> {j.items}</span>
          {j.rider ? <span className="flex items-center gap-1"><Bike className="size-3.5" strokeWidth={1.5} /> {j.rider.name}</span> : <span suppressHydrationWarning className={cn('flex items-center gap-1', j.sla.level !== 'ok' && 'font-semibold text-warning', j.sla.level === 'danger' && 'text-danger')}><Clock className="size-3.5" strokeWidth={1.5} /> {waited} min</span>}
          {j.etaSeconds != null && <span>ETA {fmtEta(j.etaSeconds)}</span>}
          {j.pendingOffers > 0 && <span className="flex items-center gap-1 text-accent"><Radar className="size-3.5" strokeWidth={1.5} /> {j.pendingOffers} offered</span>}
          {!j.ready && WAITING.has(j.status) && <span>Preparing</span>}
        </div>
        {problems.length > 0 && (
          <div className="mt-2 flex flex-wrap gap-1">
            {problems.map((p) => <Chip key={p} tone="danger" dot>{PROBLEM_LABEL[p]}</Chip>)}
          </div>
        )}
      </div>
    </button>
  );
}

function RiderRow({ r, selected, onSelect, drop }: { r: RiderAdmin; selected: boolean; onSelect: () => void; drop?: (orderId: string) => void }) {
  const [over, setOver] = useState(false);
  return (
    <button
      type="button"
      onClick={onSelect}
      onDragOver={drop ? (e) => { e.preventDefault(); setOver(true); } : undefined}
      onDragLeave={() => setOver(false)}
      onDrop={drop ? (e) => { e.preventDefault(); setOver(false); drop(e.dataTransfer.getData('text/plain')); } : undefined}
      className={cn('flex w-full items-center gap-3 border-b border-hairline px-5 py-3.5 text-left transition-colors', selected ? 'bg-accent-soft/60' : 'hover:bg-ink/[0.025]', drop && 'bg-success-soft/40', over && 'bg-success-soft')}
    >
      <RiderAvatar r={r} />
      <div className="min-w-0 flex-1">
        <div className="truncate text-sm font-semibold">{r.name}</div>
        <div className="truncate text-xs text-muted">{r.vehicle ? `${VEHICLES[r.vehicle.type] ?? r.vehicle.type}${r.vehicle.plate ? ` · ${r.vehicle.plate}` : ''}` : 'No vehicle'}</div>
      </div>
      <Chip tone={r.presence === 'IDLE' ? 'success' : r.presence === 'OFFLINE' ? 'neutral' : 'ink'} dot>{presenceLabel[r.presence]}</Chip>
    </button>
  );
}

export function RiderAvatar({ r, size = 36 }: { r: { name: string; photo: { url: string } | null; presence?: string }; size?: number }) {
  return (
    <span className="relative shrink-0" style={{ width: size, height: size }}>
      {r.photo ? (
        <img src={r.photo.url} alt="" className="size-full rounded-full object-cover" />
      ) : (
        <span className="flex size-full items-center justify-center rounded-full bg-blush font-display text-[15px]">{r.name.slice(0, 1)}</span>
      )}
      {r.presence && r.presence !== 'OFFLINE' && <span className="absolute -bottom-0.5 -right-0.5 size-3 rounded-full border-2 border-surface bg-map-rider" />}
    </span>
  );
}

function pointInPolygon(p: { lat: number; lng: number }, poly: [number, number][]) {
  let inside = false;
  for (let i = 0, j = poly.length - 1; i < poly.length; j = i++) {
    const [xi, yi] = poly[i]!;
    const [xj, yj] = poly[j]!;
    if (yi > p.lat !== yj > p.lat && p.lng < ((xj - xi) * (p.lat - yi)) / (yj - yi) + xi) inside = !inside;
  }
  return inside;
}
