import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

import 'geo.dart';

enum LocPermission { unknown, granted, denied, deniedForever, serviceOff }

class LocFix {
  const LocFix(this.point, {this.accuracy, this.heading, this.speed, this.precise = false});
  final LatLngD point;
  final double? accuracy, heading, speed;
  final bool precise;
}

bool get _testing => Platform.environment['FLUTTER_TEST'] == 'true';

/// One place for location: permission state, a fast coarse fix (last known) refined to high
/// accuracy, and a battery-aware stream for Rider Mode. Tests get a fixed fix in Mikocheni.
class LocationService {
  static const testFix = LocFix(LatLngD(-6.7712, 39.2399), accuracy: 12, precise: true);

  Future<LocPermission> permission() async {
    if (_testing) return LocPermission.granted;
    if (!await Geolocator.isLocationServiceEnabled()) return LocPermission.serviceOff;
    return _map(await Geolocator.checkPermission());
  }

  Future<LocPermission> request() async {
    if (_testing) return LocPermission.granted;
    if (!await Geolocator.isLocationServiceEnabled()) return LocPermission.serviceOff;
    return _map(await Geolocator.requestPermission());
  }

  /// Emits the last-known position at once (coarse), then refines with high-accuracy fixes until one is within
  /// [targetAccuracy] metres or [timeout] passes (checkout: 30 m / 8 s from Settings). The last fix is `precise`.
  Stream<LocFix> fixes({double targetAccuracy = 30, Duration timeout = const Duration(seconds: 8)}) async* {
    if (_testing) {
      yield testFix;
      return;
    }
    final last = await Geolocator.getLastKnownPosition();
    if (last != null) yield _fix(last, precise: false);
    final raw = Geolocator.getPositionStream(locationSettings: const LocationSettings(accuracy: LocationAccuracy.best)).map((p) => _fix(p, precise: false));
    yield* refine(raw, targetAccuracy: targetAccuracy, timeout: timeout);
  }

  /// Passes improving fixes through and ends with the best one marked `precise`: as soon as a fix is within
  /// [targetAccuracy], or when [timeout] passes (or the source ends / fails). Never emits a worse fix after a better one.
  static Stream<LocFix> refine(Stream<LocFix> raw, {required double targetAccuracy, required Duration timeout}) {
    late final StreamController<LocFix> out;
    StreamSubscription<LocFix>? sub;
    Timer? timer;
    LocFix? best;
    var done = false;
    double acc(LocFix f) => f.accuracy ?? double.infinity;
    void finish() {
      if (done) return;
      done = true;
      timer?.cancel();
      sub?.cancel();
      final b = best;
      if (b != null) out.add(LocFix(b.point, accuracy: b.accuracy, heading: b.heading, speed: b.speed, precise: true));
      out.close();
    }

    out = StreamController<LocFix>(
      onListen: () {
        timer = Timer(timeout, finish);
        sub = raw.listen(
          (f) {
            if (best != null && acc(f) > acc(best!)) return;
            best = f;
            if (acc(f) <= targetAccuracy) return finish();
            out.add(f);
          },
          onError: (Object _) => finish(),
          onDone: finish,
        );
      },
      onCancel: () {
        done = true;
        timer?.cancel();
        sub?.cancel();
      },
    );
    return out.stream;
  }

  /// Rider Mode: updates every ~10 m moved (or every few seconds via the OS), as an Android
  /// foreground service with a persistent notification / iOS background location.
  Stream<LocFix> track({required String notificationTitle, required String notificationText, int distanceFilter = 10, Duration interval = const Duration(seconds: 4)}) {
    if (_testing) return Stream.value(testFix);
    final LocationSettings settings = Platform.isAndroid
        ? AndroidSettings(
            accuracy: LocationAccuracy.high,
            distanceFilter: distanceFilter,
            intervalDuration: interval,
            foregroundNotificationConfig: ForegroundNotificationConfig(notificationTitle: notificationTitle, notificationText: notificationText, enableWakeLock: true, setOngoing: true),
          )
        : AppleSettings(accuracy: LocationAccuracy.best, distanceFilter: distanceFilter, activityType: ActivityType.otherNavigation, pauseLocationUpdatesAutomatically: false, showBackgroundLocationIndicator: true, allowBackgroundLocationUpdates: true);
    return Geolocator.getPositionStream(locationSettings: settings).map((p) => _fix(p, precise: true));
  }

  /// The exact grant, for the Rider app's telemetry and its "Location off" warning:
  /// 'always' | 'while_in_use' | 'denied' | 'off' (location services switched off).
  Future<String> access() async {
    if (_testing) return 'always';
    if (!await Geolocator.isLocationServiceEnabled()) return 'off';
    return switch (await Geolocator.checkPermission()) {
      LocationPermission.always => 'always',
      LocationPermission.whileInUse => 'while_in_use',
      _ => 'denied',
    };
  }

  Future<void> openSettings() => Geolocator.openAppSettings();

  /// The phone's Location switch (when location services are off).
  Future<void> openLocationSettings() => Geolocator.openLocationSettings();

  static LocFix _fix(Position p, {required bool precise}) => LocFix(LatLngD(p.latitude, p.longitude), accuracy: p.accuracy, heading: p.heading >= 0 ? p.heading : null, speed: p.speed, precise: precise);

  static LocPermission _map(LocationPermission p) => switch (p) {
        LocationPermission.always || LocationPermission.whileInUse => LocPermission.granted,
        LocationPermission.denied => LocPermission.denied,
        LocationPermission.deniedForever => LocPermission.deniedForever,
        LocationPermission.unableToDetermine => LocPermission.unknown,
      };
}

final locationServiceProvider = Provider<LocationService>((ref) => LocationService());
