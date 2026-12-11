import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio/just_audio.dart';

import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/core/app_providers.dart';
import 'package:roj_flutter/core/location.dart';
import 'package:roj_flutter/core/push.dart';

bool get _testing => !kIsWeb && Platform.environment['FLUTTER_TEST'] == 'true';

/// `riderApp` settings (store links, versions, sound, support phone) from the public config.
final riderAppConfigProvider = Provider<Json>((ref) => ref.watch(configProvider).value?.obj('riderApp') ?? const {});

/// "1.2.10" < "1.10.0" — numeric, missing parts are 0.
bool versionBelow(String v, String than) {
  List<int> p(String s) => s.split('+').first.split('.').map((x) => int.tryParse(x) ?? 0).toList();
  final a = p(v), b = p(than);
  for (var i = 0; i < 3; i++) {
    final x = i < a.length ? a[i] : 0, y = i < b.length ? b[i] : 0;
    if (x != y) return x < y;
  }
  return false;
}

/// True when this build is older than `riderApp.minVersion` (from the config or the app-state answer): the router
/// then shows only the force-update screen.
final updateRequiredProvider = NotifierProvider<UpdateRequired, bool>(UpdateRequired.new);

class UpdateRequired extends Notifier<bool> {
  @override
  bool build() {
    final min = ref.watch(riderAppConfigProvider).strN('minVersion');
    return min != null && versionBelow(appVersion, min);
  }

  void set(bool v) => state = v;
}

/// Google Play: the prominent disclosure was shown and accepted before asking for background location.
final disclosureProvider = NotifierProvider<Disclosure, bool>(Disclosure.new);

class Disclosure extends Notifier<bool> {
  static const _k = 'rider.bgDisclosure';
  @override
  bool build() => ref.read(prefsProvider).getBool(_k) ?? false;
  void accept() {
    state = true;
    ref.read(prefsProvider).setBool(_k, true);
  }
}

/// The order sheet's snap point, remembered for the session (peek / half / full).
final sheetSnapProvider = NotifierProvider<SheetSnap, double?>(SheetSnap.new);

class SheetSnap extends Notifier<double?> {
  @override
  double? build() => null;
  void set(double v) => state = v;
}

/// The assignment sound (`assets/sounds/{riderApp.assignmentSound}.wav`) + vibration. Off when
/// `delivery_dispatch.assignmentSound` is false (vibration still plays).
class AssignmentAlert {
  AssignmentAlert(this.ref);
  final Ref ref;
  AudioPlayer? _player;
  int played = 0; // tests read it

  String get sound => ref.read(riderAppConfigProvider).str('assignmentSound', 'chime');
  bool get soundOn => ref.read(configProvider).value?.obj('delivery_dispatch')?['assignmentSound'] != false;

  Future<void> play({bool force = false}) async {
    played++;
    HapticFeedback.heavyImpact();
    unawaited(Future<void>.delayed(const Duration(milliseconds: 180), HapticFeedback.heavyImpact));
    if ((!soundOn && !force) || _testing) return;
    try {
      final p = _player ??= AudioPlayer();
      await p.setAsset('assets/sounds/$sound.wav');
      await p.seek(Duration.zero);
      await p.play();
    } catch (e) {
      debugPrint('assignment sound: $e');
    }
  }

  void dispose() => _player?.dispose();
}

final assignmentAlertProvider = Provider<AssignmentAlert>((ref) {
  final a = AssignmentAlert(ref);
  ref.onDispose(a.dispose);
  return a;
});

/// Reports this install to Admin → Riders → App (`POST /rider/app-state`): version, platform, push and location
/// permission. On sign-in, on resume and after permission changes. The answer can force the update screen.
Future<void> reportAppState(Ref ref) async {
  if (!ref.read(sessionProvider).signedIn) return;
  try {
    final loc = await ref.read(locationServiceProvider).access();
    final push = await ref.read(pushServiceProvider).enabled();
    final r = await ref.read(apiProvider).post<Json>('/rider/app-state', {
      'version': appVersion,
      'platform': kIsWeb ? 'web' : (Platform.isIOS ? 'ios' : 'android'),
      'pushEnabled': ?push,
      'location': loc,
    });
    if (r.flag('updateRequired')) ref.read(updateRequiredProvider.notifier).set(true);
  } on ApiException {
    // Telemetry never blocks the rider.
  }
}

final appStateReporterProvider = Provider<void>((ref) {
  final listener = AppLifecycleListener(onResume: () => reportAppState(ref));
  ref.onDispose(listener.dispose);
  ref.listen<SessionState>(sessionProvider, (prev, next) {
    if (next.signedIn && prev?.signedIn != true) reportAppState(ref);
  }, fireImmediately: true);
});
