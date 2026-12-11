import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/core/app_providers.dart';
import 'package:roj_flutter/core/calls.dart';
import 'package:roj_flutter/core/error_tracking.dart';
import 'package:roj_flutter/core/push.dart';

import 'app.dart';

/// The Rider app's notification channels (RIDER_APP_M4 §3.5). The server sends new jobs on "assignments"
/// (android/app/src/main/res/raw/job.wav), other job events on "job_updates" and order chat on "chat".
const riderChannels = [
  AndroidNotificationChannel(
    'assignments',
    'Assignments',
    description: 'New deliveries assigned to you',
    importance: Importance.max,
    sound: RawResourceAndroidNotificationSound('job'),
    playSound: true,
  ),
  AndroidNotificationChannel('job_updates', 'Job updates', description: 'Changes to your deliveries', importance: Importance.high),
  AndroidNotificationChannel('chat', 'Chat', description: 'Messages from customers', importance: Importance.high),
  PushService.callsChannel,
];

/// Overrides that make the shared code behave as the Rider app: sessions, push tokens and sign-in are rider-scoped.
List<Override> riderOverrides(SharedPreferences prefs, {TokenStore? tokens}) => [
  prefsProvider.overrideWithValue(prefs),
  tokenStoreProvider.overrideWithValue(tokens ?? TokenStore(backup: PrefsKv(prefs))),
  appKindProvider.overrideWithValue('rider'),
  pushChannelsProvider.overrideWithValue(riderChannels),
  callRoleProvider.overrideWithValue('rider'),
];

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  final prefs = await SharedPreferences.getInstance();
  await ErrorTracking.run(prefs, app: 'rider', appRunner: () => runApp(ProviderScope(overrides: riderOverrides(prefs), child: const RiderApp())));
}
