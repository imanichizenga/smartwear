// Test doubles for the Rider app: the API served from fixtures (the exact JSON the server returns), a realtime
// socket the test drives, a fixed location, and a url_launcher that records what it was asked to open.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher_platform_interface/link.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/core/app_providers.dart';
import 'package:roj_flutter/core/location.dart';
import 'package:roj_flutter/core/realtime.dart';
import 'package:roj_flutter/l10n/strings.dart';
import 'package:roj_flutter/ui/sw_image.dart';
import 'package:roj_flutter/core/geo.dart';
import 'package:roj_rider/features/battery.dart';
import 'package:roj_rider/features/navigation.dart';
import 'package:roj_rider/main.dart';

final root = Directory.current.path; // apps/rider
Json fx(String name) => Map<String, dynamic>.from(jsonDecode(File('$root/test/fixtures/$name.json').readAsStringSync()) as Map);
final Map<String, String> _mediaIndex = Map<String, String>.from(jsonDecode(File('$root/test/fixtures/media_index.json').readAsStringSync()) as Map);

/// Serves fixtures by path; records every POST so tests can assert what the app sent.
class FixtureApi extends Api {
  FixtureApi(TokenStore t, {Map<String, Object Function()>? overrides}) : overrides = {...?overrides}, super(t, dio: Dio());
  final Map<String, Object Function()> overrides;
  final posts = <(String, Object?)>[];
  final gets = <(String, Map<String, dynamic>?)>[];

  @override
  Future<T> get<T>(String path, {Map<String, dynamic>? query}) async {
    gets.add((path, query));
    final o = overrides[path];
    if (o != null) return o() as T;
    final Object body = switch (path) {
      '/rider/me' => fx('rider_me'),
      '/rider/history' => fx('rider_history'),
      '/rider/documents' => fx('rider_documents'),
      '/config/public' => fx('config'),
      _ when path.endsWith('/route') => fx('rider_route'),
      _ when path.startsWith('/rider/jobs/') => fx('rider_job_done'),
      _ when path.startsWith('/chat/threads/') => fx('chat'),
      _ => <String, dynamic>{},
    };
    return body as T;
  }

  @override
  Future<T> post<T>(String path, [Object? body, Map<String, String>? headers]) async {
    posts.add((path, body));
    final o = overrides['POST $path'];
    if (o != null) return o() as T;
    return switch (path) {
          '/rider/app-state' => {'ok': true, 'updateRequired': false},
          '/chat/threads' => {'id': 't-1'},
          // Calls are disabled in the fixture config: the server logs a native call and hands back the number.
          '/calls' => {'id': 'c-1', 'mode': 'native', 'status': 'native', 'tel': '+255713000999', 'other': {'role': 'customer', 'phone': '+255713000999'}},
          _ => <String, dynamic>{},
        }
        as T;
  }

  @override
  Future<T> patch<T>(String path, [Object? body]) async => <String, dynamic>{} as T;
}

/// A socket the test controls: `emit` a server event, `up` / `down` the connection.
class FakeRealtime extends Realtime {
  FakeRealtime(super.api);
  final _ev = StreamController<RtEvent>.broadcast();
  final _conn = StreamController<bool>.broadcast();
  bool upNow = true;
  final sent = <Map<String, dynamic>>[];

  void serverSends(RtEvent e) => _ev.add(e);
  void setUp(bool v) {
    upNow = v;
    _conn.add(v);
  }

  @override
  Stream<RtEvent> get events => _ev.stream;
  @override
  Stream<bool> get connected => _conn.stream;
  @override
  bool get isConnected => upNow;
  @override
  void ensure() {}
  @override
  void Function() subscribe(String room) => () {};
  @override
  bool sendLocation(Map<String, dynamic> fix) {
    if (!upNow) return false;
    sent.add(fix);
    return true;
  }

  @override
  bool emit(Map<String, dynamic> m) => upNow;
}

/// A location you drive from the test: [move] emits a fix to everyone tracking.
class DrivenLoc extends LocationService {
  DrivenLoc(this.fix);
  LocFix fix;
  final _c = StreamController<LocFix>.broadcast();
  void move(LocFix f) {
    fix = f;
    _c.add(f);
  }

  @override
  Stream<LocFix> fixes({RefinerConfig config = const RefinerConfig()}) => Stream.value(fix);
  @override
  Stream<LocFix> track({
    required String notificationTitle,
    required String notificationText,
    int distanceFilter = 10,
    Duration interval = const Duration(seconds: 4),
  }) async* {
    yield fix;
    yield* _c.stream;
  }
}

class FixedLoc extends LocationService {
  FixedLoc([this.fix = LocationService.testFix]);
  final LocFix fix;
  @override
  Stream<LocFix> fixes({RefinerConfig config = const RefinerConfig()}) => Stream.value(fix);
  @override
  Stream<LocFix> track({
    required String notificationTitle,
    required String notificationText,
    int distanceFilter = 10,
    Duration interval = const Duration(seconds: 4),
  }) => Stream.value(fix);
}

class SignedIn extends SessionNotifier {
  SignedIn(this.user);
  final Json? user;
  @override
  SessionState build() => SessionState(user: user, ready: true);
  @override
  Future<void> restore() async {}
}

/// Records launched URLs (tel:, maps…) instead of leaving the app.
class FakeLauncher extends Fake with MockPlatformInterfaceMixin implements UrlLauncherPlatform {
  final launched = <String>[];
  bool Function(String) handles = (_) => true;
  @override
  LinkDelegate? get linkDelegate => null;
  @override
  Future<bool> canLaunch(String url) async => true;
  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    launched.add(url);
    return handles(url);
  }

  @override
  Future<bool> launch(
    String url, {
    required bool useSafariVC,
    required bool useWebView,
    required bool enableJavaScript,
    required bool enableDomStorage,
    required bool universalLinksOnly,
    required Map<String, String> headers,
    String? webOnlyWindowName,
  }) async {
    launched.add(url);
    return handles(url);
  }
}

ImageProvider fixtureImage(String url) {
  final folder = (Uri.parse(url).path.split('/')..removeLast()).join('/');
  final f = _mediaIndex[folder];
  if (f != null) return FileImage(File('$root/test/fixtures/media/$f'));
  return MemoryImage(base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMB/6X6N2cAAAAASUVORK5CYII='));
}

Future<void> loadFonts() async {
  Future<void> family(String name, List<String> files) async {
    final l = FontLoader(name);
    for (final f in files) {
      l.addFont(Future.value(ByteData.view(File('$root/assets/fonts/$f').readAsBytesSync().buffer)));
    }
    await l.load();
  }

  await family('Fraunces', ['Fraunces-300.ttf', 'Fraunces-400.ttf', 'Fraunces-500.ttf', 'Fraunces-600.ttf', 'Fraunces-300-italic.ttf']);
  await family('Manrope', ['Manrope-400.ttf', 'Manrope-500.ttf', 'Manrope-600.ttf', 'Manrope-700.ttf']);
  await family('Lucide300', ['Lucide300.ttf']);
}

/// Maps §5: stands in for the Google Navigation SDK. [result] decides how `start` ends; [arrive] fires the SDK's
/// arrival; [calls] records what the app asked for.
class FakeNavigator implements RiderNavigator {
  NavStart result = NavStart.started;
  final calls = <String>[];
  final _arrivals = StreamController<void>.broadcast();
  void arrive() => _arrivals.add(null);

  @override
  Stream<void> get arrivals => _arrivals.stream;
  @override
  Future<NavStart> start({required LatLngD to, required String title, required String termsTitle, required String company, required bool voice}) async {
    calls.add('start:${to.lat.toStringAsFixed(4)},${to.lng.toStringAsFixed(4)}|voice=$voice');
    return result;
  }

  @override
  Future<void> setVoice(bool on) async => calls.add('voice:$on');
  @override
  Future<void> stop() async => calls.add('stop');
  @override
  Widget view({required bool dark}) => ColoredBox(key: const ValueKey('fake-nav-view'), color: dark ? const Color(0xFF1B2233) : const Color(0xFFDDE5EE));
}

/// A ready-to-pump Rider app: fixture API, fake socket, fixed location, signed in (unless [user] is null).
class Harness {
  Harness._(this.container, this.api, this.rt, this.launcher, this.nav);
  final ProviderContainer container;
  final FakeNavigator nav;
  final FixtureApi api;
  final FakeRealtime rt;
  final FakeLauncher launcher;

  static Future<Harness> create({
    Map<String, Object Function()>? overrides,
    bool signedIn = true,
    Map<String, Object> prefs = const {},
    String locale = 'en',
    List<Override> extra = const [],
    LocFix? here,
    LocationService? loc,
  }) async {
    swImageProvider = fixtureImage;
    SharedPreferences.setMockInitialValues({'rider.bgDisclosure': true, ...prefs});
    final p = await SharedPreferences.getInstance();
    final tokens = TokenStore(secure: MemoryKv(), backup: MemoryKv());
    final api = FixtureApi(tokens, overrides: overrides);
    final rt = FakeRealtime(api);
    final launcher = FakeLauncher();
    UrlLauncherPlatform.instance = launcher;
    final me = fx('rider_me').obj('rider')!;
    final nav = FakeNavigator();
    final container = ProviderContainer(
      overrides: [
        ...riderOverrides(p, tokens: tokens),
        riderNavigatorProvider.overrideWithValue(nav),
        apiProvider.overrideWithValue(api),
        realtimeProvider.overrideWithValue(rt),
        locationServiceProvider.overrideWithValue(loc ?? FixedLoc(here ?? LocationService.testFix)),
        if (signedIn) sessionProvider.overrideWith(() => SignedIn({'id': 'u1', 'name': me.str('name'), 'phone': me.str('phone'), 'isRider': true})),
        ...extra,
      ],
    );
    container.read(localeProvider.notifier).set(locale);
    return Harness._(container, api, rt, launcher, nav);
  }
}

/// Pumps frames without waiting for idle (the gold loader and maps animate forever).
Future<void> settle(WidgetTester t, {int rounds = 12}) async {
  for (var i = 0; i < rounds; i++) {
    await t.pump(const Duration(milliseconds: 120));
  }
}

void phone(WidgetTester t, {double width = 390, double height = 844, double textScale = 1}) {
  t.view.physicalSize = Size(width * 3, height * 3);
  t.view.devicePixelRatio = 3;
  t.view.padding = const FakeViewPadding(top: 47 * 3, bottom: 34 * 3);
  t.view.viewPadding = const FakeViewPadding(top: 47 * 3, bottom: 34 * 3);
  t.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(t.view.reset);
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
}

/// M10 §5: the battery-optimisation helper without the platform channel.
class FakeBattery implements BatteryHelper {
  FakeBattery(this.manufacturer, {this.ignoring = false});
  final String manufacturer;
  bool ignoring;
  int asks = 0, vendorOpens = 0;
  @override
  Future<BatteryInfo> info() async => BatteryInfo(manufacturer: manufacturer, brand: manufacturer, model: 'X', ignoring: ignoring, supported: true);
  @override
  Future<bool> requestIgnore() async {
    asks++;
    ignoring = true;
    return true;
  }

  @override
  Future<bool> openVendor() async {
    vendorOpens++;
    return true;
  }
}
