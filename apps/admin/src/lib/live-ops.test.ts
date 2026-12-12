import { describe, expect, it } from 'vitest';
import { labelScale, labelWidth, placeLabels, problemsOf, routeMidpoint } from './live-ops';
import type { DispatchBoard, DispatchJob, RiderAdmin } from './ops';

const cfg: DispatchBoard['problemSettings'] = { stuckMinutes: 20, riderSilentMinutes: 3, etaGraceMinutes: 5, noRiderAlertMinutes: 5 };
const NOW = Date.parse('2026-12-11T10:00:00Z');
const ago = (min: number) => new Date(NOW - min * 60_000).toISOString();

const job = (p: Partial<DispatchJob>): DispatchJob => ({
  jobId: 'j1', orderId: 'o1', number: 'RJ-1', status: 'EN_ROUTE', orderStatus: 'ON_THE_WAY', placedAt: ago(30), store: { id: 's', name: 'Store' },
  dropoff: { lat: -6.77, lng: 39.24, area: 'Msasani' }, rider: { id: 'r1', name: 'Juma' }, etaSeconds: 300, route: null, searchingSince: ago(29),
  lastStepAt: ago(2), promisedBy: null, ready: true, sla: { level: 'ok', label: null }, total: 1000, items: 1, pendingOffers: 0, ...p,
});
const rider = (p: Partial<RiderAdmin> = {}) => ({ id: 'r1', presence: 'EN_ROUTE', location: { lat: 0, lng: 0, heading: null, at: ago(0.5) }, ...p }) as RiderAdmin;

describe('routeMidpoint', () => {
  it('is halfway by distance, not by vertex count', () => {
    const m = routeMidpoint([{ lat: 0, lng: 0 }, { lat: 0, lng: 0.001 }, { lat: 0, lng: 0.004 }])!;
    expect(m.lat).toBe(0);
    expect(m.lng).toBeCloseTo(0.002, 6);
  });
  it('handles one point and none', () => {
    expect(routeMidpoint([{ lat: 1, lng: 2 }])).toEqual({ lat: 1, lng: 2 });
    expect(routeMidpoint([])).toBeNull();
  });
});

describe('placeLabels', () => {
  const box = (id: string, x: number, y: number, priority = 0) => ({ id, x, y, w: 120, h: 24, priority });
  it('keeps separate labels where they are', () => {
    const p = placeLabels([box('a', 100, 100), box('b', 400, 300)]);
    expect(p.a).toEqual({ dx: 0, dy: 0, hidden: false });
    expect(p.b).toEqual({ dx: 0, dy: 0, hidden: false });
  });
  it('nudges overlapping labels apart, the higher priority stays put', () => {
    const p = placeLabels([box('low', 100, 100, 1), box('high', 104, 102, 5)]);
    expect(p.high).toEqual({ dx: 0, dy: 0, hidden: false });
    expect(p.low!.hidden).toBe(false);
    expect(Math.abs(p.low!.dy) + Math.abs(p.low!.dx)).toBeGreaterThan(20);
  });
  it('culls labels with no free spot, but never the selected one', () => {
    const many = Array.from({ length: 14 }, (_, i) => box(`l${i}`, 200, 200, i));
    const p = placeLabels([...many, box('sel', 200, 200, 100)]);
    expect(p.sel!.hidden).toBe(false);
    expect(Object.values(p).filter((x) => x.hidden).length).toBeGreaterThan(0);
  });
  it('culls off-screen anchors', () => {
    expect(placeLabels([box('far', 5000, 100)], { w: 800, h: 600 }).far!.hidden).toBe(true);
  });
});

describe('label size', () => {
  it('scales with zoom within 0.85–1.1 and grows with the text', () => {
    expect(labelScale(8)).toBe(0.85);
    expect(labelScale(20)).toBe(1.1);
    expect(labelWidth('#RJ-1042 · 6 min')).toBeGreaterThan(labelWidth('#RJ-1'));
  });
});

describe('problemsOf (mirrors the server)', () => {
  it('a healthy job has none', () => {
    expect(problemsOf(job({}), rider(), NOW, cfg)).toEqual([]);
  });
  it('no rider after the alert time, or NO_RIDER', () => {
    expect(problemsOf(job({ status: 'SEARCHING', rider: null, searchingSince: ago(6) }), undefined, NOW, cfg)).toEqual(['no_rider']);
    expect(problemsOf(job({ status: 'SEARCHING', rider: null, searchingSince: ago(2) }), undefined, NOW, cfg)).toEqual([]);
    expect(problemsOf(job({ status: 'NO_RIDER', rider: null, searchingSince: ago(1) }), undefined, NOW, cfg)).toEqual(['no_rider']);
  });
  it('rider offline: presence OFFLINE or silent past the limit', () => {
    expect(problemsOf(job({}), rider({ presence: 'OFFLINE' }), NOW, cfg)).toEqual(['rider_offline']);
    expect(problemsOf(job({}), rider({ location: { lat: 0, lng: 0, heading: null, at: ago(4) } }), NOW, cfg)).toEqual(['rider_offline']);
    expect(problemsOf(job({}), undefined, NOW, cfg)).toEqual(['rider_offline']);
    // M10 §5: online but no fix for over a minute (and less than the silent limit) → location lost.
    expect(problemsOf(job({}), rider({ location: { lat: 0, lng: 0, heading: null, at: ago(1.5) } }), NOW, cfg)).toEqual(['location_lost']);
    expect(problemsOf(job({}), rider({ location: { lat: 0, lng: 0, heading: null, at: ago(0.5) } }), NOW, cfg)).toEqual([]);
  });
  it('stuck after the last step, and ETA blown past promise + grace', () => {
    expect(problemsOf(job({ lastStepAt: ago(21) }), rider(), NOW, cfg)).toEqual(['stuck']);
    expect(problemsOf(job({ promisedBy: ago(4) }), rider(), NOW, cfg)).toEqual([]);
    expect(problemsOf(job({ promisedBy: ago(6) }), rider(), NOW, cfg)).toEqual(['eta_blown']);
  });
});
