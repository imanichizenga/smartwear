'use client';

import { useEffect, useMemo, useRef, useState } from 'react';
import { Pause, Play, X } from 'lucide-react';
import { Button } from '@/components/ui/button';
import { cn } from '@/lib/cn';
import { bearing, type LatLng } from '@/lib/geo';
import type { JobReplay } from '@/lib/ops';

const SPEEDS = [8, 30, 120];

/** Where the rider was at `t` (ms) along the recorded pings, interpolated between the two fixes around it. */
export function replayAt(points: JobReplay['points'], t: number): { pos: LatLng; heading: number | null; index: number } | null {
  if (points.length === 0) return null;
  const times = points.map((p) => Date.parse(p.at));
  if (t <= times[0]!) return { pos: points[0]!, heading: points[0]!.heading, index: 0 };
  for (let i = 1; i < points.length; i++) {
    if (t <= times[i]!) {
      const a = points[i - 1]!, b = points[i]!;
      const f = (t - times[i - 1]!) / Math.max(1, times[i]! - times[i - 1]!);
      return { pos: { lat: a.lat + (b.lat - a.lat) * f, lng: a.lng + (b.lng - a.lng) * f }, heading: b.heading ?? bearing(a, b), index: i - 1 };
    }
  }
  const last = points[points.length - 1]!;
  return { pos: last, heading: last.heading, index: points.length - 1 };
}

/** Replay state: a clock over the trip (play at 8×/30×/120×, scrub, restart at the end). Reduce Motion → no autoplay. */
export function useReplay(data: JobReplay | undefined) {
  const start = data?.points.length ? Date.parse(data.points[0]!.at) : 0;
  const end = data?.points.length ? Date.parse(data.points[data.points.length - 1]!.at) : 0;
  const id = data?.jobId ?? '';
  // State is keyed by job: opening another replay starts at its beginning (and autoplays unless Reduce Motion).
  const [clock, setClock] = useState<{ id: string; t: number }>({ id: '', t: 0 });
  const [play, setPlay] = useState<{ id: string; on: boolean }>({ id: '', on: false });
  const [speed, setSpeed] = useState(SPEEDS[1]!);
  const raf = useRef<number | null>(null);
  const autoplay = (data?.points.length ?? 0) > 1 && !(typeof window !== 'undefined' && window.matchMedia('(prefers-reduced-motion: reduce)').matches);
  const t = clock.id === id ? clock.t : start;
  const playing = play.id === id ? play.on : autoplay;
  const setT = (v: number | ((x: number) => number)) => setClock((c) => ({ id, t: typeof v === 'function' ? v(c.id === id ? c.t : start) : v }));
  const setPlaying = (v: boolean | ((p: boolean) => boolean)) => setPlay((p) => ({ id, on: typeof v === 'function' ? v(p.id === id ? p.on : autoplay) : v }));
  useEffect(() => {
    if (!playing) return;
    let last = performance.now();
    const tick = (now: number) => {
      const dt = now - last;
      last = now;
      setT((x) => {
        const n = x + dt * speed;
        if (n >= end) {
          setPlaying(false);
          return end;
        }
        return n;
      });
      raf.current = requestAnimationFrame(tick);
    };
    raf.current = requestAnimationFrame(tick);
    return () => {
      if (raf.current) cancelAnimationFrame(raf.current);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [playing, speed, end, id]);
  const at = useMemo(() => (data ? replayAt(data.points, t) : null), [data, t]);
  const travelled = useMemo(() => (data && at ? [...data.points.slice(0, at.index + 1), at.pos] : []), [data, at]);
  return {
    t, start, end, at, travelled, playing, speed,
    setT: (v: number) => {
      setPlaying(false);
      setT(v);
    },
    toggle: () => {
      if (!playing && t >= end) setT(start);
      setPlaying((p) => !p);
    },
    cycleSpeed: () => setSpeed((s) => SPEEDS[(SPEEDS.indexOf(s) + 1) % SPEEDS.length]!),
  };
}

const STEP_SHORT: Record<string, string> = { accepted: 'Assigned', started: 'Start', at_store: 'Store', picked_up: 'Pickup', en_route: 'On the way', arrived: 'Arrived', completed: 'Delivered', cancelled: 'Cancelled' };

/** The scrubber over the map: play/pause, speed, time, and the trip's steps as ticks on the track. */
export function ReplayBar({ data, r, onClose }: { data: JobReplay; r: ReturnType<typeof useReplay>; onClose: () => void }) {
  const span = Math.max(1, r.end - r.start);
  const clock = (ms: number) => new Date(ms).toLocaleTimeString('en-GB', { hour: '2-digit', minute: '2-digit', second: '2-digit' });
  return (
    <div className="sw-rise rounded-md border border-hairline bg-surface p-3 shadow-sheet" data-testid="replay-bar">
      <div className="flex items-center gap-3">
        <Button size="icon-sm" variant="primary" aria-label={r.playing ? 'Pause replay' : 'Play replay'} onClick={r.toggle} icon={r.playing ? <Pause strokeWidth={1.5} /> : <Play strokeWidth={1.5} />} disabled={data.points.length < 2} />
        <button type="button" onClick={r.cycleSpeed} className="h-8 rounded-sm border border-hairline px-2 text-[12px] font-semibold tabular hover:border-ink/40" aria-label="Replay speed">{r.speed}×</button>
        <div className="min-w-0 flex-1">
          <div className="flex items-baseline justify-between gap-2">
            <span className="truncate text-[13px] font-semibold">Replay · {data.number}{data.rider ? ` · ${data.rider.name}` : ''}</span>
            <span className="text-xs tabular text-muted" suppressHydrationWarning>{data.points.length ? clock(r.t) : '—'}</span>
          </div>
        </div>
        <Button size="icon-sm" variant="ghost" aria-label="Close replay" onClick={onClose} icon={<X strokeWidth={1.5} />} />
      </div>
      {data.points.length < 2 ? (
        <p className="mt-2 text-[13px] text-muted">No recorded trip for this delivery (the rider app wasn’t sharing location).</p>
      ) : (
        <div className="relative mt-3">
          <input
            type="range"
            min={r.start}
            max={r.end}
            step={1000}
            value={r.t}
            onChange={(e) => r.setT(Number(e.target.value))}
            aria-label="Replay position"
            className="sw-range w-full accent-[var(--sw-ink)]"
          />
          <div className="pointer-events-none relative mt-1 h-4">
            {Object.entries(data.steps).map(([k, at]) => {
              const x = ((Date.parse(at!) - r.start) / span) * 100;
              if (x < 0 || x > 100) return null;
              return (
                <span key={k} className={cn('absolute -translate-x-1/2 whitespace-nowrap text-[10px] font-semibold text-muted', k === 'completed' && 'text-success')} style={{ left: `${x}%` }}>
                  {STEP_SHORT[k] ?? k}
                </span>
              );
            })}
          </div>
        </div>
      )}
    </div>
  );
}
