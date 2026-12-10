import { describe, expect, it } from 'vitest';
import { distanceM, RouteFollower, RouteLine, DEAD_RECKON_MS } from '../follow';

// An L-shaped street: 500 m east, then 500 m north (a straight line would cut across the block).
const A = { lat: -6.77, lng: 39.24 };
const B = { lat: -6.77, lng: 39.24 + 500 / (111_320 * Math.cos((6.77 * Math.PI) / 180)) };
const C = { lat: -6.77 + 500 / 110_574, lng: B.lng };
const ROUTE = [A, B, C];
const along = (m: number) => new RouteLine(ROUTE).at(m);

describe('RouteFollower', () => {
  it('moves along the route, not across the corner, over the gap between fixes', () => {
    const f = new RouteFollower();
    f.setRoute(ROUTE, 0);
    f.push(along(400), 0);
    f.push(along(600), 3000); // 3 s later, round the corner
    const mid = f.state(4500); // half way through the 3 s glide → 500 m = the corner itself
    expect(distanceM(mid, B)).toBeLessThan(3);
    const end = f.state(6000);
    expect(distanceM(end, along(600))).toBeLessThan(3);
  });

  it('never moves backwards on the route', () => {
    const f = new RouteFollower();
    f.setRoute(ROUTE, 0);
    f.push(along(300), 0);
    f.push(along(320), 3000);
    f.state(6000);
    f.push(along(290), 9000); // GPS wobble behind the shown position
    for (let t = 9000; t <= 12000; t += 500) {
      expect(new RouteLine(ROUTE).project(f.state(t)).along).toBeGreaterThanOrEqual(319);
    }
  });

  it('dead-reckons for at most 3 s when a fix is late, then holds', () => {
    const f = new RouteFollower();
    f.setRoute(ROUTE, 0);
    f.push({ ...along(100), speed: 10 }, 0);
    f.push({ ...along(130), speed: 10 }, 3000); // glide until 6000
    const line = new RouteLine(ROUTE);
    expect(line.project(f.state(6000)).along).toBeCloseTo(130, 0);
    expect(line.project(f.state(7000)).along).toBeCloseTo(140, 0); // +1 s at 10 m/s
    expect(line.project(f.state(6000 + DEAD_RECKON_MS)).along).toBeCloseTo(160, 0);
    expect(line.project(f.state(20000)).along).toBeCloseTo(160, 0); // held
    expect(f.moving(20000)).toBe(false);
  });

  it('turns the short way round and eases the bearing', () => {
    const f = new RouteFollower();
    f.setRoute(ROUTE, 0);
    f.push({ ...along(100), heading: 90 }, 0);
    f.push(along(150), 1000);
    expect(f.state(1500).heading).toBeCloseTo(90, 0); // still the first street (east)
    f.push(along(700), 2000);
    const hs: number[] = [];
    for (let t = 2100; t <= 3800; t += 100) hs.push(f.state(t).heading!);
    // after the corner the street runs north (0°): reached through 45°, never via 180°
    expect(hs.at(-1)).toBeLessThan(5);
    expect(hs.every((h) => h <= 90.5 || h >= 355)).toBe(true);
  });

  it('off the route it glides in a straight line; Reduce Motion snaps', () => {
    const f = new RouteFollower();
    f.setRoute(ROUTE, 0);
    const away = { lat: A.lat - 0.01, lng: A.lng };
    f.push(A, 0);
    f.push(away, 1000);
    expect(distanceM(f.state(1000 + 2400), away)).toBeLessThan(1);
    const r = new RouteFollower(true);
    r.setRoute(ROUTE, 0);
    r.push(along(100), 0);
    r.push(along(400), 1000);
    expect(distanceM(r.state(1000), along(400))).toBeLessThan(1);
  });

  it('a new route continues from where the marker is shown', () => {
    const f = new RouteFollower();
    f.setRoute(ROUTE, 0);
    f.push(along(200), 0);
    f.push(along(260), 3000);
    const before = f.state(4500);
    f.setRoute([before, C], 4500); // re-route from here
    expect(distanceM(f.state(4500), before)).toBeLessThan(1);
  });
});
