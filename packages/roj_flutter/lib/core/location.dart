import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:wifi_scan/wifi_scan.dart';

import 'geo.dart';
import 'location_refiner.dart';

export 'location_refiner.dart' show FixConfidence, RefinerConfig;

enum LocPermission { unknown, granted, denied, deniedForever, serviceOff }

class LocFix {
  const LocFix(
    this.point, {
    this.accuracy,
    this.heading,
    this.speed,
    this.precise = false,
    this.confidence = FixConfidence.low,
    this.samples = 1,
    this.mocked = false,
    this.approximate = false,
    this.elapsed,
  });
  final LatLngD point;
  final double? accuracy, heading, speed;

  /// The final answer of a refinement (no better fix is coming).
  final bool precise;
  final FixConfidence confidence;

  /// Agreeing GPS fixes behind the estimate.
  final int samples;

  /// A mock-location provider produced it (Android). Flagged, never silently trusted.
  final bool mocked;

  /// The user granted approximate location only (Android 12+ / iOS 14+ reduced accuracy).
  final bool approximate;

  /// Time from the start of the refinement to this fix.
  final Duration? elapsed;
}

/// One nearby Wi-Fi access point, in the Geolocation API's shape (Maps §2 indoor fallback).
class AccessPoint {
  const AccessPoint(this.macAddress, {this.signalStrength, this.channel});
  final String macAddress;
  final int? signalStrength, channel;
  Map<String, dynamic> toJson() => {'macAddress': macAddress, 'signalStrength': ?signalStrength, 'channel': ?channel};
}

bool get _testing => Platform.environment['FLUTTER_TEST'] == 'true';

/// The Info.plist `NSLocationTemporaryUsageDescriptionDictionary` key explaining why checkout needs a precise fix.
const preciseLocationPurposeKey = 'DeliveryAddress';

/// One place for location: permission state (precise vs approximate), turning location services on, a refined
/// fix with a confidence level (core/location_refiner.dart), nearby Wi-Fi for the indoor fallback, and a
/// battery-aware stream for Rider Mode. Tests get a fixed, confident fix in Mikocheni.
class LocationService {
  static const testFix = LocFix(LatLngD(-6.7712, 39.2399), accuracy: 12, precise: true, confidence: FixConfidence.high, samples: 3);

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

  /// True when the user allowed only approximate location (Android 12+ "Approximate", iOS 14+ "Precise: Off").
  Future<bool> isApproximate() async {
    if (_testing) return false;
    try {
      return await Geolocator.getLocationAccuracy() == LocationAccuracyStatus.reduced;
    } catch (_) {
      return false; // no permission yet, or a platform without the distinction
    }
  }

  /// Asks for precise location after explaining why. iOS: a one-time full-accuracy prompt for this purpose
  /// (Info.plist `NSLocationTemporaryUsageDescriptionDictionary.DeliveryAddress`). Android 12+: asking again
  /// shows the system's "Change to precise location" dialog. Returns true when precise access is now granted.
  Future<bool> requestPrecise() async {
    if (_testing) return true;
    try {
      if (Platform.isIOS) {
        return await Geolocator.requestTemporaryFullAccuracy(purposeKey: preciseLocationPurposeKey) == LocationAccuracyStatus.precise;
      }
      await Geolocator.requestPermission();
      return await Geolocator.getLocationAccuracy() == LocationAccuracyStatus.precise;
    } catch (_) {
      return false;
    }
  }

  /// One tap to turn location services on. Android: asking for a fix makes Google Play services show its
  /// "Turn on location" dialog (geolocator's FusedLocationClient resolves the settings check); if that isn't
  /// possible, the Location settings page opens. iOS can't switch it from an app: Settings opens.
  Future<bool> turnOnServices() async {
    if (_testing) return true;
    if (await Geolocator.isLocationServiceEnabled()) return true;
    if (Platform.isAndroid) {
      try {
        await Geolocator.getCurrentPosition(locationSettings: AndroidSettings(accuracy: LocationAccuracy.high, timeLimit: const Duration(seconds: 8)));
        return true;
      } on LocationServiceDisabledException {
        // The user said no, or the dialog isn't available on this phone.
      } catch (_) {
        if (await Geolocator.isLocationServiceEnabled()) return true;
      }
    }
    await Geolocator.openLocationSettings();
    return Geolocator.isLocationServiceEnabled();
  }

  /// The platform settings for a refinement: Android's Fused Location Provider (not the legacy LocationManager)
  /// at high accuracy, every second; iOS kCLLocationAccuracyBest.
  static LocationSettings refineSettings() => Platform.isAndroid
      ? AndroidSettings(accuracy: LocationAccuracy.best, forceLocationManager: false, intervalDuration: const Duration(seconds: 1))
      : Platform.isIOS
      ? AppleSettings(accuracy: LocationAccuracy.best, activityType: ActivityType.other, pauseLocationUpdatesAutomatically: false)
      : const LocationSettings(accuracy: LocationAccuracy.best);

  /// The last known position first (instant, `confidence: low`, only to centre the map), then refined estimates
  /// (core/location_refiner.dart) until [config]'s target accuracy or timeout; the last one is `precise`.
  Stream<LocFix> fixes({RefinerConfig config = const RefinerConfig()}) async* {
    if (_testing) {
      yield testFix;
      return;
    }
    final approximate = await isApproximate();
    final last = await Geolocator.getLastKnownPosition();
    if (last != null) yield LocFix(LatLngD(last.latitude, last.longitude), accuracy: last.accuracy, mocked: last.isMocked, approximate: approximate);
    final raw = Geolocator.getPositionStream(locationSettings: refineSettings()).map(rawOf);
    await for (final f in LocationRefiner.refine(raw, config)) {
      yield LocFix(
        f.point,
        accuracy: f.accuracy,
        precise: f.done,
        // Approximate permission caps confidence: Android/iOS deliberately blur the position.
        confidence: approximate ? FixConfidence.low : f.confidence,
        samples: f.samples,
        mocked: f.mocked,
        approximate: approximate,
        elapsed: f.elapsed,
      );
    }
  }

  static RawFix rawOf(Position p) => RawFix(LatLngD(p.latitude, p.longitude), accuracy: p.accuracy, timestamp: p.timestamp, mocked: p.isMocked, speed: p.speed, heading: p.heading >= 0 ? p.heading : null);

  /// Nearby Wi-Fi access points for the Geolocation API (Android only: iOS has no public API). Empty when the
  /// phone can't scan (no precise permission, Wi-Fi off, or Android's scan throttling) — the caller just skips
  /// the fallback. MACs leave the phone once, for this estimate, and are never stored.
  Future<List<AccessPoint>> nearbyAccessPoints() async {
    if (_testing || !Platform.isAndroid) return const [];
    try {
      final w = WiFiScan.instance;
      if (await w.canStartScan(askPermissions: false) == CanStartScan.yes) await w.startScan();
      if (await w.canGetScannedResults(askPermissions: false) != CanGetScannedResults.yes) return const [];
      final aps = await w.getScannedResults();
      return [for (final a in aps) if (a.bssid.isNotEmpty) AccessPoint(a.bssid, signalStrength: a.level, channel: wifiChannel(a.frequency))];
    } catch (_) {
      return const [];
    }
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
    return Geolocator.getPositionStream(locationSettings: settings).map(
      (p) => LocFix(LatLngD(p.latitude, p.longitude), accuracy: p.accuracy, heading: p.heading >= 0 ? p.heading : null, speed: p.speed, precise: true, mocked: p.isMocked),
    );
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

  /// One fresh fix right now (Rider Mode's stand-still check: the tracking stream sends nothing while the phone
  /// doesn't move). Null when the phone can't get one in [timeLimit]; throws on a permission or service problem.
  Future<LocFix?> currentFix({Duration timeLimit = const Duration(seconds: 15)}) async {
    if (_testing) return testFix;
    try {
      final p = await Geolocator.getCurrentPosition(
        locationSettings: Platform.isAndroid ? AndroidSettings(accuracy: LocationAccuracy.high, timeLimit: timeLimit) : LocationSettings(accuracy: LocationAccuracy.high, timeLimit: timeLimit),
      );
      return LocFix(LatLngD(p.latitude, p.longitude), accuracy: p.accuracy, heading: p.heading >= 0 ? p.heading : null, speed: p.speed, precise: true, mocked: p.isMocked);
    } on TimeoutException {
      return null;
    }
  }

  /// Runtime best practice, one tap: location switched off → the system's "Turn on location" dialog; not allowed
  /// yet → the permission dialog; "Don't ask again" (or no dialog came) → the app's settings page; only "While
  /// using the app" → the background ("Allow all the time") page; otherwise the phone's Location settings.
  Future<void> fixAccess() async {
    if (_testing) return;
    final a = await access();
    if (a == 'off') {
      await turnOnServices();
      return;
    }
    if (a == 'always') {
      await Geolocator.openLocationSettings();
      return;
    }
    final asked = DateTime.now();
    final p = await Geolocator.requestPermission();
    final noDialog = DateTime.now().difference(asked) < const Duration(milliseconds: 400);
    if (p == LocationPermission.deniedForever || p == LocationPermission.denied || (noDialog && p != LocationPermission.always)) {
      await Geolocator.openAppSettings();
    }
  }

  Future<void> openSettings() => Geolocator.openAppSettings();

  /// The phone's Location switch (when location services are off).
  Future<void> openLocationSettings() => Geolocator.openLocationSettings();

  static LocPermission _map(LocationPermission p) => switch (p) {
    LocationPermission.always || LocationPermission.whileInUse => LocPermission.granted,
    LocationPermission.denied => LocPermission.denied,
    LocationPermission.deniedForever => LocPermission.deniedForever,
    LocationPermission.unableToDetermine => LocPermission.unknown,
  };
}

/// Wi-Fi channel from a frequency in MHz (2.4 GHz, 5 GHz and 6 GHz bands).
int? wifiChannel(int mhz) {
  if (mhz == 2484) return 14;
  if (mhz >= 2412 && mhz <= 2472) return (mhz - 2407) ~/ 5;
  if (mhz >= 5160 && mhz <= 5885) return (mhz - 5000) ~/ 5;
  if (mhz >= 5955 && mhz <= 7115) return (mhz - 5950) ~/ 5;
  return null;
}

final locationServiceProvider = Provider<LocationService>((ref) => LocationService());
