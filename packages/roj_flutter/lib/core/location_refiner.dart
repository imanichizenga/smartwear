import 'dart:async';
import 'dart:math' as math;

import 'geo.dart';

/// How far a location fix can be trusted (Maps §2). Drives auto-confirm vs. the confirm-pin sheet; the server
/// applies the same rule (`commerce/services/checkout.py` `fix_confidence`).
enum FixConfidence { low, medium, high }

/// One position sample from the platform (decoupled from geolocator's `Position` so the maths is testable).
class RawFix {
  const RawFix(this.point, {required this.accuracy, required this.timestamp, this.mocked = false, this.speed, this.heading});
  final LatLngD point;
  final double accuracy; // metres, 68 % radius
  final DateTime timestamp;
  final bool mocked;
  final double? speed, heading;
}

class RefinerConfig {
  const RefinerConfig({
    this.targetAccuracy = 15,
    this.timeout = const Duration(seconds: 10),
    this.maxAge = const Duration(seconds: 10),
    this.highAccuracy = 15,
    this.mediumAccuracy = 50,
    this.minSamples = 2,
    this.window = const Duration(seconds: 6),
    this.maxWindowSamples = 5,
    this.maxSpeed = 55,
  });

  /// From `checkout` in the public config (Admin → Settings → Checkout).
  factory RefinerConfig.fromCheckout(Map<String, dynamic>? ck) {
    num n(String k, num d) => (ck?[k] is num) ? ck![k] as num : d;
    return RefinerConfig(
      targetAccuracy: n('locateTargetAccuracyMeters', 15).toDouble(),
      timeout: Duration(seconds: n('locateTimeoutSeconds', 10).toInt()),
      maxAge: Duration(seconds: n('maxFixAgeSeconds', 10).toInt()),
      highAccuracy: n('highConfidenceAccuracyMeters', 15).toDouble(),
      mediumAccuracy: n('autoConfirmAccuracyMeters', 50).toDouble(),
      minSamples: n('highConfidenceMinSamples', 2).toInt(),
    );
  }

  /// Stop once the estimate is this good (and backed by [minSamples] agreeing fixes)…
  final double targetAccuracy;

  /// …or after this long, taking the best seen.
  final Duration timeout;

  /// Older fixes are ignored (a cached fix from across town must never confirm an address).
  final Duration maxAge;
  final double highAccuracy, mediumAccuracy;
  final int minSamples;

  /// The averaging window: the best [maxWindowSamples] fixes from the last [window].
  final Duration window;
  final int maxWindowSamples;

  /// m/s. A fix implying a faster jump from the estimate (beyond both accuracy radii) is an outlier.
  final double maxSpeed;
}

/// The refiner's current answer.
class RefinedFix {
  const RefinedFix(this.point, {required this.accuracy, required this.confidence, required this.samples, required this.mocked, required this.done, required this.elapsed});
  final LatLngD point;
  final double accuracy;
  final FixConfidence confidence;

  /// Agreeing fixes behind the estimate.
  final int samples;

  /// A mock-location provider produced one of the fixes: flagged, never silently trusted (confidence is low).
  final bool mocked;

  /// The refiner stopped (target reached, timeout, or the source ended).
  final bool done;
  final Duration elapsed;
}

enum RejectReason { stale, invalid, outlier }

/// Best-fix algorithm (Maps §2): reject stale, invalid and outlier fixes; flag mocked ones; average the best
/// fixes of a sliding window weighted by 1/accuracy²; stop at the target accuracy or the timeout.
class LocationRefiner {
  LocationRefiner(this.config, {DateTime Function()? now}) : _now = now ?? DateTime.now {
    _started = _now();
  }

  final RefinerConfig config;
  final DateTime Function() _now;
  late final DateTime _started;
  final List<RawFix> _window = [];
  RefinedFix? _best;
  bool _mockedSeen = false;
  final Map<RejectReason, int> rejected = {for (final r in RejectReason.values) r: 0};

  RefinedFix? get best => _best;
  bool get reachedTarget => _best != null && _best!.accuracy <= config.targetAccuracy && _best!.samples >= config.minSamples;

  /// Feeds one fix; returns the new estimate, or null if the fix was rejected (the estimate is unchanged).
  RefinedFix? add(RawFix f) {
    final now = _now();
    if (!f.accuracy.isFinite || f.accuracy <= 0 || !f.point.lat.isFinite || !f.point.lng.isFinite) return _reject(RejectReason.invalid);
    if (now.difference(f.timestamp) > config.maxAge) return _reject(RejectReason.stale);
    final est = _best;
    if (est != null && _window.isNotEmpty) {
      final d = distanceMeters(est.point, f.point);
      final last = _window.reduce((a, b) => a.timestamp.isAfter(b.timestamp) ? a : b);
      final dt = math.max(1.0, f.timestamp.difference(last.timestamp).inMilliseconds.abs() / 1000);
      final slack = est.accuracy + f.accuracy;
      final jumps = (d - slack) / dt > config.maxSpeed;
      final disagrees = d > 3 * slack && _window.length >= 2;
      if (jumps || disagrees) {
        // A much better fix that disagrees means the earlier ones were wrong (a stale network fix, a reflection):
        // start over from it. Otherwise the new fix is the outlier.
        if (f.accuracy * 2 < est.accuracy) {
          _window.clear();
        } else {
          return _reject(RejectReason.outlier);
        }
      }
    }
    if (f.mocked) _mockedSeen = true;
    _window.add(f);
    final newest = _window.map((x) => x.timestamp).reduce((a, b) => a.isAfter(b) ? a : b);
    _window.removeWhere((x) => newest.difference(x.timestamp) > config.window);
    _window.sort((a, b) => a.accuracy.compareTo(b.accuracy));
    if (_window.length > config.maxWindowSamples) _window.removeRange(config.maxWindowSamples, _window.length);
    _best = _estimate(done: false);
    return _best;
  }

  RefinedFix? _reject(RejectReason r) {
    rejected[r] = rejected[r]! + 1;
    return null;
  }

  RefinedFix _estimate({required bool done}) {
    var sw = 0.0, lat = 0.0, lng = 0.0;
    for (final x in _window) {
      final w = 1 / (x.accuracy * x.accuracy);
      sw += w;
      lat += x.point.lat * w;
      lng += x.point.lng * w;
    }
    final mean = LatLngD(lat / sw, lng / sw);
    final minAcc = _window.first.accuracy;
    // Fixes from one receiver are correlated, so averaging can't beat the best fix by much: never claim better than
    // 80 % of it. Samples count only while they agree (each within its own radius + the best radius of the mean).
    final agreeing = _window.where((x) => distanceMeters(x.point, mean) <= x.accuracy + minAcc).length;
    final acc = agreeing >= 2 ? math.max(minAcc * 0.8, 1 / math.sqrt(sw)) : minAcc;
    return RefinedFix(mean, accuracy: acc, confidence: confidenceOf(acc, agreeing, mocked: _mockedSeen), samples: agreeing, mocked: _mockedSeen, done: done, elapsed: _now().difference(_started));
  }

  FixConfidence confidenceOf(double accuracy, int samples, {bool mocked = false, bool approximate = false}) {
    if (mocked || approximate) return FixConfidence.low;
    if (accuracy <= config.highAccuracy && samples >= config.minSamples) return FixConfidence.high;
    if (accuracy <= config.mediumAccuracy) return FixConfidence.medium;
    return FixConfidence.low;
  }

  /// The final answer (marks it done), or null if no fix was ever accepted.
  RefinedFix? finish() {
    if (_window.isEmpty) return null;
    return _best = _estimate(done: true);
  }

  /// Improving estimates from [raw]; the last one has `done: true` — when the target is reached, after
  /// [RefinerConfig.timeout], or when [raw] ends / fails. Never emits a worse estimate after a better one.
  static Stream<RefinedFix> refine(Stream<RawFix> raw, RefinerConfig config, {DateTime Function()? now}) {
    final r = LocationRefiner(config, now: now);
    late final StreamController<RefinedFix> out;
    StreamSubscription<RawFix>? sub;
    Timer? timer;
    var closed = false;
    double? shown;
    void finish() {
      if (closed) return;
      closed = true;
      timer?.cancel();
      sub?.cancel();
      final f = r.finish();
      if (f != null) out.add(f);
      out.close();
    }

    out = StreamController<RefinedFix>(
      onListen: () {
        timer = Timer(config.timeout, finish);
        sub = raw.listen(
          (f) {
            final e = r.add(f);
            if (e == null) return;
            if (r.reachedTarget) return finish();
            if (shown == null || e.accuracy <= shown!) {
              shown = e.accuracy;
              out.add(e);
            }
          },
          onError: (Object _) => finish(),
          onDone: finish,
        );
      },
      onCancel: () {
        closed = true;
        timer?.cancel();
        sub?.cancel();
      },
    );
    return out.stream;
  }
}
