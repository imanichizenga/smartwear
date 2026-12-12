/// Maps §4 — traffic on a route: Google's speed reading intervals as polyline point ranges `[{from, to, speed}]`
/// (NORMAL | SLOW | TRAFFIC_JAM). Maps draw the route in ink, then these segments on top (amber slow, deep red jam).
/// Twin of packages/shared/src/delivery/traffic.ts.
library;

enum TrafficSpeed { slow, jam }

class TrafficSegment<P> {
  TrafficSegment(this.speed, this.points);
  final TrafficSpeed speed;
  final List<P> points;
}

/// The slow and jammed stretches of [points] (consecutive equal-speed intervals merged). Out-of-range or empty
/// intervals are ignored, so stale traffic against a newer polyline never throws.
List<TrafficSegment<P>> trafficSegments<P>(List<P> points, List<dynamic>? intervals) {
  final out = <TrafficSegment<P>>[];
  final last = points.length - 1;
  int prevEnd = -1;
  for (final raw in intervals ?? const []) {
    if (raw is! Map) continue;
    final speed = switch (raw['speed']) { 'SLOW' => TrafficSpeed.slow, 'TRAFFIC_JAM' => TrafficSpeed.jam, _ => null };
    if (speed == null) continue;
    final a = ((raw['from'] as num?)?.floor() ?? 0).clamp(0, last < 0 ? 0 : last);
    final b = ((raw['to'] as num?)?.floor() ?? 0).clamp(0, last < 0 ? 0 : last);
    if (b <= a) continue;
    if (out.isNotEmpty && out.last.speed == speed && prevEnd == a) {
      out.last.points.addAll(points.sublist(a + 1, b + 1));
    } else {
      out.add(TrafficSegment(speed, points.sublist(a, b + 1)));
    }
    prevEnd = b;
  }
  return out;
}

/// [traffic] for a polyline that lost its first [offset] points (the part already driven): indices shifted down,
/// clamped at 0, so the stretches stay on the same road.
List<Map<String, dynamic>> shiftTraffic(List<dynamic>? traffic, int offset) => [
      for (final raw in traffic ?? const [])
        if (raw is Map && raw['to'] is num && (raw['to'] as num) - offset > 0)
          {'from': ((raw['from'] as num? ?? 0) - offset).clamp(0, 1 << 30), 'to': (raw['to'] as num) - offset, 'speed': raw['speed']},
    ];

/// "+6 min traffic": the delay worth mentioning (≥ 2 min), in whole minutes; null otherwise.
int? trafficDelayMinutes(num? delaySeconds) => delaySeconds == null || delaySeconds < 120 ? null : (delaySeconds / 60).round();
