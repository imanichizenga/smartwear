import 'dart:math' as math;

import 'geo.dart';

/// Smooth rider motion between realtime fixes — the Dart twin of `packages/shared/src/delivery/follow.ts`.
///
/// * Each fix is projected onto the current route; the marker travels *along the route* from where it is shown to
///   the fix, over the gap between the last two fixes (never straight across buildings).
/// * It never moves backwards on the route: a fix behind the shown progress holds the marker.
/// * When a fix is late it keeps going at the last speed for at most 3 s (dead reckoning), then holds.
/// * Off the route (> 40 m) or without one, it glides in a straight line. The bearing turns the short way, eased.
/// Pure and clock-free (`now` in ms) so it is unit-tested without a ticker.
const onRouteMeters = 40.0;
const deadReckonMs = 3000.0;
const _minGlideMs = 400.0, _maxGlideMs = 5000.0, _defaultGlideMs = 1200.0;

class FollowState {
  const FollowState(this.point, this.heading);
  final LatLngD point;
  final double? heading;
}

class RouteLine {
  RouteLine(this.pts) {
    for (var i = 1; i < pts.length; i++) {
      cum.add(cum[i - 1] + distanceMeters(pts[i - 1], pts[i]));
    }
  }
  final List<LatLngD> pts;
  final List<double> cum = [0];
  double get length => cum.last;

  /// Distance along the line of the closest point to [p], and how far [p] is from the line.
  ({double along, double off}) project(LatLngD p) {
    var along = 0.0, off = double.infinity;
    final kx = math.cos(p.lat * math.pi / 180) * 111320, ky = 110574.0;
    for (var i = 1; i < pts.length; i++) {
      final a = pts[i - 1], b = pts[i];
      final ax = (a.lng - p.lng) * kx, ay = (a.lat - p.lat) * ky;
      final bx = (b.lng - p.lng) * kx, by = (b.lat - p.lat) * ky;
      final dx = bx - ax, dy = by - ay;
      final len2 = dx * dx + dy * dy;
      final t = len2 > 0 ? (-(ax * dx + ay * dy) / len2).clamp(0.0, 1.0) : 0.0;
      final d = math.sqrt(math.pow(ax + dx * t, 2) + math.pow(ay + dy * t, 2));
      if (d < off) {
        off = d;
        along = cum[i - 1] + (cum[i] - cum[i - 1]) * t;
      }
    }
    return (along: along, off: off);
  }

  FollowState at(double along) {
    final s = along.clamp(0.0, length);
    var i = 1;
    while (i < cum.length - 1 && cum[i] < s) {
      i++;
    }
    final a = pts[i - 1], b = i < pts.length ? pts[i] : a;
    final seg = cum[i] - cum[i - 1];
    final t = seg > 0 ? (s - cum[i - 1]) / seg : 0.0;
    return FollowState(a.lerp(b, t), seg > 0 ? bearingDeg(a, b) : null);
  }
}

class _Leg {
  _Leg.route(this.fromS, this.toS, this.t0, this.ms, this.speed) : fromP = null, toP = null;
  _Leg.line(LatLngD this.fromP, LatLngD this.toP, this.t0, this.ms) : fromS = 0, toS = 0, speed = 0;
  final double fromS, toS, t0, ms, speed;
  final LatLngD? fromP, toP;
  bool get isRoute => fromP == null;
}

class RouteFollower {
  RouteFollower({this.reduceMotion = false});
  final bool reduceMotion;
  RouteLine? _route;
  _Leg? _leg;
  double? _lastFixAt, _fixHeading;
  double _gapMs = _defaultGlideMs, _progress = 0;
  FollowState? _shown;

  /// A new route (re-route / next leg): motion continues from where the marker is shown.
  void setRoute(List<LatLngD>? points, double now) {
    final pos = _shown != null ? state(now) : null;
    _route = points != null && points.length >= 2 ? RouteLine(points) : null;
    _leg = null;
    if (pos != null && _route != null) {
      final pr = _route!.project(pos.point);
      _progress = pr.off <= onRouteMeters ? pr.along : 0;
    }
  }

  void push(LatLngD fix, double now, {double? heading, double? speed}) {
    if (_lastFixAt != null) _gapMs = (now - _lastFixAt!).clamp(_minGlideMs, _maxGlideMs);
    _lastFixAt = now;
    if (heading != null) _fixHeading = heading;
    final cur = _shown != null ? state(now) : null;
    if (cur == null || reduceMotion) {
      _leg = null;
      _shown = FollowState(fix, heading ?? _fixHeading);
      if (_route != null) {
        final pr = _route!.project(fix);
        if (pr.off <= onRouteMeters) _progress = math.max(_progress, pr.along);
      }
      return;
    }
    final pr = _route?.project(fix);
    if (_route != null && pr != null && pr.off <= onRouteMeters) {
      final here = _route!.project(cur.point);
      final from = here.off <= onRouteMeters ? math.max(_progress, here.along) : here.along;
      final to = math.max(from, pr.along); // never backwards
      final v = speed != null && speed > 0 ? speed : (to - from) / (_gapMs / 1000);
      _leg = _Leg.route(from, to, now, _gapMs, v);
      _progress = to;
    } else {
      _leg = _Leg.line(cur.point, fix, now, math.min(_gapMs, _defaultGlideMs * 2));
    }
    _shown = cur;
  }

  FollowState state(double now) {
    final leg = _leg;
    if (leg == null) return _shown ?? const FollowState(darEsSalaam, null);
    final t = (now - leg.t0) / leg.ms;
    late FollowState pos;
    if (leg.isRoute && _route != null) {
      var along = leg.fromS + (leg.toS - leg.fromS) * t.clamp(0.0, 1.0);
      if (t > 1) {
        final extra = math.min(now - leg.t0 - leg.ms, deadReckonMs) / 1000;
        along = math.min(_route!.length, leg.toS + math.max(0, leg.speed) * extra);
      }
      _progress = math.max(_progress, along);
      pos = _route!.at(along);
    } else if (!leg.isRoute) {
      final e = 1 - math.pow(1 - t.clamp(0.0, 1.0), 3).toDouble();
      pos = FollowState(leg.fromP!.lerp(leg.toP!, e), _fixHeading);
    } else {
      pos = _shown ?? const FollowState(darEsSalaam, null);
    }
    final target = pos.heading ?? _fixHeading;
    final prev = _shown?.heading;
    final h = target == null ? prev : (prev == null || reduceMotion ? target : lerpAngle(prev, target, 0.25));
    _shown = FollowState(pos.point, h);
    return _shown!;
  }

  bool moving(double now) {
    final leg = _leg;
    if (leg == null) return false;
    return now - leg.t0 < leg.ms + (leg.isRoute ? deadReckonMs : 0);
  }
}
