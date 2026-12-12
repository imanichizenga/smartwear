import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:roj_flutter/core/app_providers.dart';

/// M10 §5 — the location watchdog's inputs: when sharing started (for this job or Online), the last fix the OS gave
/// us, and whether the server told us it lost us (`job.location_lost`). The banner applies the 60 s rule.
class LocationWatch {
  const LocationWatch({this.since, this.lastFix, this.serverLost = false, this.forJob = false});
  final DateTime? since, lastFix;
  final bool serverLost;

  /// Sharing for an order (the warning is only for active jobs).
  final bool forJob;

  static const lostAfter = Duration(seconds: 60);

  bool lostAt(DateTime now) {
    if (!forJob || since == null) return false;
    if (serverLost) return true;
    return now.difference(lastFix ?? since!) > lostAfter;
  }
}

final locationWatchProvider = sessionScoped(NotifierProvider<LocationWatchNotifier, LocationWatch>(LocationWatchNotifier.new));

class LocationWatchNotifier extends Notifier<LocationWatch> {
  @override
  LocationWatch build() => const LocationWatch();

  void started({required bool forJob, DateTime? at}) => state = LocationWatch(since: at ?? DateTime.now(), forJob: forJob);
  void stopped() => state = const LocationWatch();
  void fix([DateTime? at]) => state = LocationWatch(since: state.since, lastFix: at ?? DateTime.now(), forJob: state.forJob);
  void serverLost() => state = LocationWatch(since: state.since ?? DateTime.now(), lastFix: state.lastFix, serverLost: true, forJob: true);
}
