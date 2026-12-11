import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:roj_flutter/core/geo.dart';
import 'package:roj_flutter/core/location_refiner.dart';

/// Maps §2 best-fix algorithm: stale, invalid, outlier and mocked fixes; accuracy-weighted convergence; confidence.
void main() {
  final t0 = DateTime.utc(2026, 12, 11, 9);
  const home = LatLngD(-6.7712, 39.2399);
  LatLngD north(LatLngD p, double m) => LatLngD(p.lat + m / 111320, p.lng);
  RawFix fix(double metersNorth, double acc, int sec, {bool mocked = false}) => RawFix(north(home, metersNorth), accuracy: acc, timestamp: t0.add(Duration(seconds: sec)), mocked: mocked);

  LocationRefiner refiner({int nowSec = 0}) => LocationRefiner(const RefinerConfig(), now: () => t0.add(Duration(seconds: nowSec)));

  test('stale and invalid fixes are rejected', () {
    final r = LocationRefiner(const RefinerConfig(), now: () => t0.add(const Duration(seconds: 30)));
    expect(r.add(fix(0, 8, 0)), isNull, reason: '30 s old');
    expect(r.add(RawFix(home, accuracy: double.nan, timestamp: t0.add(const Duration(seconds: 30)))), isNull);
    expect(r.add(RawFix(home, accuracy: 0, timestamp: t0.add(const Duration(seconds: 30)))), isNull);
    expect(r.rejected[RejectReason.stale], 1);
    expect(r.rejected[RejectReason.invalid], 2);
    expect(r.best, isNull);
  });

  test('converges on the accuracy-weighted mean and reaches high confidence with agreeing fixes', () {
    final r = refiner(nowSec: 3);
    final a = r.add(fix(6, 12, 1))!;
    expect(a.samples, 1);
    expect(a.confidence, FixConfidence.medium, reason: 'one fix is never "high"');
    expect(r.reachedTarget, isFalse);
    final b = r.add(fix(-2, 6, 2))!;
    // Weighted towards the 6 m fix: (6/144 + -2/36) / (1/144 + 1/36) = -0.4 m north.
    expect(distanceMeters(b.point, north(home, -0.4)), lessThan(0.5));
    expect(b.samples, 2);
    expect(b.accuracy, closeTo(5.367, 0.01), reason: '1/sqrt(1/12² + 1/6²)');
    // Many agreeing fixes can't beat 80 % of the best one (one receiver's errors are correlated).
    for (var i = 0; i < 4; i++) {
      r.add(fix(0, 6, 2));
    }
    expect(r.best!.accuracy, closeTo(6 * 0.8, 0.01));
    expect(b.confidence, FixConfidence.high);
    expect(r.reachedTarget, isTrue);
  });

  test('an impossible jump is an outlier; a much better disagreeing fix restarts the window', () {
    final r = refiner(nowSec: 4);
    r.add(fix(0, 10, 1));
    r.add(fix(3, 10, 2));
    expect(r.add(fix(900, 12, 3)), isNull, reason: '900 m in 1 s');
    expect(r.rejected[RejectReason.outlier], 1);
    // The coarse start was a stale network fix 400 m off; a tight GPS fix replaces it.
    final r2 = refiner(nowSec: 4);
    r2.add(fix(400, 80, 1));
    final g = r2.add(fix(0, 6, 3))!;
    expect(distanceMeters(g.point, home), lessThan(0.5));
    expect(g.samples, 1);
  });

  test('mocked fixes are flagged and never confident', () {
    final r = refiner(nowSec: 3);
    r.add(fix(0, 5, 1, mocked: true));
    final m = r.add(fix(1, 5, 2, mocked: true))!;
    expect(m.mocked, isTrue);
    expect(m.confidence, FixConfidence.low);
  });

  test('the window keeps only the best recent fixes', () {
    final r = refiner(nowSec: 20);
    r.add(fix(0, 40, 10));
    for (var i = 1; i <= 7; i++) {
      r.add(fix(i * 0.5, 10.0 + i, 10 + i));
    }
    final b = r.best!;
    expect(b.samples, lessThanOrEqualTo(5));
    expect(b.accuracy, lessThan(12));
  });

  test('confidence from config: thresholds come from the public config', () {
    final c = RefinerConfig.fromCheckout({'locateTargetAccuracyMeters': 20, 'locateTimeoutSeconds': 6, 'highConfidenceAccuracyMeters': 10, 'autoConfirmAccuracyMeters': 40, 'highConfidenceMinSamples': 3, 'maxFixAgeSeconds': 5});
    final r = LocationRefiner(c);
    expect(c.timeout, const Duration(seconds: 6));
    expect(r.confidenceOf(9, 3), FixConfidence.high);
    expect(r.confidenceOf(9, 2), FixConfidence.medium);
    expect(r.confidenceOf(39, 3), FixConfidence.medium);
    expect(r.confidenceOf(41, 3), FixConfidence.low);
    expect(r.confidenceOf(5, 9, approximate: true), FixConfidence.low);
  });

  test('stream: stops at the target, or takes the best at the timeout', () {
    fakeAsync((fa) {
      final src = StreamController<RawFix>();
      final got = <RefinedFix>[];
      var clock = t0;
      LocationRefiner.refine(src.stream, const RefinerConfig(), now: () => clock).listen(got.add);
      src.add(RawFix(home, accuracy: 30, timestamp: clock));
      fa.flushMicrotasks();
      clock = clock.add(const Duration(seconds: 1));
      src.add(RawFix(north(home, 2), accuracy: 9, timestamp: clock));
      fa.flushMicrotasks();
      clock = clock.add(const Duration(seconds: 1));
      src.add(RawFix(north(home, 1), accuracy: 8, timestamp: clock));
      fa.flushMicrotasks();
      expect(got.last.done, isTrue);
      expect(got.last.confidence, FixConfidence.high);
      expect(got.where((f) => f.done).length, 1);
      // Accuracies shown never get worse.
      for (var i = 1; i < got.length; i++) {
        expect(got[i].accuracy, lessThanOrEqualTo(got[i - 1].accuracy + 1e-9));
      }
    });

    fakeAsync((fa) {
      final src = StreamController<RawFix>();
      final got = <RefinedFix>[];
      LocationRefiner.refine(src.stream, const RefinerConfig(), now: () => t0).listen(got.add);
      src.add(RawFix(home, accuracy: 45, timestamp: t0));
      fa.elapse(const Duration(seconds: 11));
      expect(got.last.done, isTrue);
      expect(got.last.accuracy, 45);
      expect(got.last.confidence, FixConfidence.medium);
    });
  });
}
