// The Dart twin of packages/shared/src/delivery/__tests__/follow.test.ts: smooth rider motion between fixes.
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:roj_flutter/core/follow.dart';
import 'package:roj_flutter/core/geo.dart';

const a = LatLngD(-6.77, 39.24);
final b = LatLngD(-6.77, 39.24 + 500 / (111320 * math.cos(6.77 * math.pi / 180)));
final c = LatLngD(-6.77 + 500 / 110574, b.lng);
final route = [a, b, c];
LatLngD along(double m) => RouteLine(route).at(m).point;
double progress(FollowState s) => RouteLine(route).project(s.point).along;

void main() {
  test('moves along the route, round the corner, over the gap between fixes', () {
    final f = RouteFollower()..setRoute(route, 0);
    f.push(along(400), 0);
    f.push(along(600), 3000);
    expect(distanceMeters(f.state(4500).point, b), lessThan(3));
    expect(distanceMeters(f.state(6000).point, along(600)), lessThan(3));
  });

  test('never moves backwards on the route', () {
    final f = RouteFollower()..setRoute(route, 0);
    f.push(along(300), 0);
    f.push(along(320), 3000);
    f.state(6000);
    f.push(along(290), 9000);
    for (var t = 9000.0; t <= 12000; t += 500) {
      expect(progress(f.state(t)), greaterThanOrEqualTo(319));
    }
  });

  test('dead-reckons for at most 3 s when a fix is late, then holds', () {
    final f = RouteFollower()..setRoute(route, 0);
    f.push(along(100), 0, speed: 10);
    f.push(along(130), 3000, speed: 10);
    expect(progress(f.state(6000)), closeTo(130, 1));
    expect(progress(f.state(7000)), closeTo(140, 1));
    expect(progress(f.state(9000)), closeTo(160, 1));
    expect(progress(f.state(20000)), closeTo(160, 1));
    expect(f.moving(20000), isFalse);
  });

  test('turns the short way round', () {
    final f = RouteFollower()..setRoute(route, 0);
    f.push(along(100), 0, heading: 90);
    f.push(along(150), 1000);
    f.push(along(700), 2000);
    final hs = [for (var t = 2100.0; t <= 3800; t += 100) f.state(t).heading!];
    expect(hs.last, lessThan(5));
    expect(hs.every((h) => h <= 90.5 || h >= 355), isTrue);
  });

  test('off the route glides straight; Reduce Motion snaps', () {
    final f = RouteFollower()..setRoute(route, 0);
    const away = LatLngD(-6.78, 39.24);
    f.push(a, 0);
    f.push(away, 1000);
    expect(distanceMeters(f.state(3400).point, away), lessThan(1));
    final r = RouteFollower(reduceMotion: true)..setRoute(route, 0);
    r.push(along(100), 0);
    r.push(along(400), 1000);
    expect(distanceMeters(r.state(1000).point, along(400)), lessThan(1));
  });
}
