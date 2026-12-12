import 'package:flutter_test/flutter_test.dart';
import 'package:roj_flutter/core/traffic.dart';

void main() {
  const pts = [0, 1, 2, 3, 4, 5, 6];
  test('only slow and jammed stretches, inclusive of their end point', () {
    final s = trafficSegments(pts, [
      {'from': 0, 'to': 2, 'speed': 'NORMAL'},
      {'from': 2, 'to': 4, 'speed': 'SLOW'},
      {'from': 4, 'to': 5, 'speed': 'TRAFFIC_JAM'},
    ]);
    expect(s.map((x) => x.speed), [TrafficSpeed.slow, TrafficSpeed.jam]);
    expect(s.map((x) => x.points), [[2, 3, 4], [4, 5]]);
  });
  test('merges consecutive equal speeds and ignores broken intervals', () {
    expect(trafficSegments(pts, [{'from': 1, 'to': 2, 'speed': 'SLOW'}, {'from': 2, 'to': 4, 'speed': 'SLOW'}]).single.points, [1, 2, 3, 4]);
    expect(trafficSegments(pts, [{'from': 5, 'to': 40, 'speed': 'SLOW'}, {'from': 3, 'to': 3, 'speed': 'SLOW'}, 'x']).single.points, [5, 6]);
    expect(trafficSegments(<int>[], [{'from': 0, 'to': 2, 'speed': 'SLOW'}]), isEmpty);
    expect(trafficSegments(pts, null), isEmpty);
  });
  test('delay minutes', () {
    expect(trafficDelayMinutes(90), isNull);
    expect(trafficDelayMinutes(348), 6);
  });
}
