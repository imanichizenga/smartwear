import { describe, expect, it } from 'vitest';
import { trafficDelayMinutes, trafficSegments } from '../traffic';

const pts = [0, 1, 2, 3, 4, 5, 6];

describe('trafficSegments', () => {
  it('returns only slow and jammed stretches, inclusive of their end point', () => {
    const segs = trafficSegments(pts, [
      { from: 0, to: 2, speed: 'NORMAL' },
      { from: 2, to: 4, speed: 'SLOW' },
      { from: 4, to: 5, speed: 'TRAFFIC_JAM' },
      { from: 5, to: 6, speed: 'NORMAL' },
    ]);
    expect(segs).toEqual([
      { speed: 'SLOW', points: [2, 3, 4] },
      { speed: 'TRAFFIC_JAM', points: [4, 5] },
    ]);
  });
  it('merges consecutive intervals of the same speed', () => {
    expect(trafficSegments(pts, [{ from: 1, to: 2, speed: 'SLOW' }, { from: 2, to: 4, speed: 'SLOW' }])).toEqual([{ speed: 'SLOW', points: [1, 2, 3, 4] }]);
  });
  it('never throws on stale or broken intervals', () => {
    expect(trafficSegments(pts, [{ from: 5, to: 40, speed: 'SLOW' }, { from: 3, to: 3, speed: 'SLOW' }, { from: 9, to: 12, speed: 'TRAFFIC_JAM' }])).toEqual([{ speed: 'SLOW', points: [5, 6] }]);
    expect(trafficSegments([], [{ from: 0, to: 2, speed: 'SLOW' }])).toEqual([]);
    expect(trafficSegments(pts, null)).toEqual([]);
  });
});

describe('trafficDelayMinutes', () => {
  it('mentions delays of two minutes or more', () => {
    expect(trafficDelayMinutes(90)).toBeNull();
    expect(trafficDelayMinutes(348)).toBe(6);
    expect(trafficDelayMinutes(null)).toBeNull();
  });
});
