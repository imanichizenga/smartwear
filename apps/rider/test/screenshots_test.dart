// Renders every Rider app screen with the real fonts, photos and fixtures (the API's exact JSON) at 360 and 390 dp,
// text scale 1.0 and 1.3, light and dark → docs/screenshots/rider/<width>-<scale>-<name>-<theme>.png.
// Any layout overflow fails the shot, so this doubles as the layout regression suite in CI.
//
//   flutter test test/screenshots_test.dart              (all)
//   SHOTS=08-home,14-order flutter test test/...         (a subset)
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/core/app_providers.dart';
import 'package:roj_flutter/core/calls.dart';
import 'package:roj_flutter/core/geo.dart';
import 'package:roj_flutter/core/location.dart';
import 'package:roj_flutter/ui/splash.dart';
import 'package:roj_rider/app.dart';
import 'package:roj_rider/features/battery.dart';
import 'package:roj_rider/router.dart';
import 'package:roj_rider/state/location_watch.dart';
import 'package:roj_rider/state/app_state.dart';

import 'support.dart' hide settle;

final _only = (Platform.environment['SHOTS'] ?? '').split(',').where((e) => e.isNotEmpty).toList();
final _out = Directory('$root/../../docs/screenshots/rider')..createSync(recursive: true);

class Shot {
  const Shot(this.name, this.path, {this.overrides = const {}, this.signedIn = true, this.snap, this.after, this.prefs = const {}, this.here = _onTheWay, this.extra = const []});
  final String name, path;
  final LocFix here;
  final Map<String, Object Function()> overrides;
  final bool signedIn;
  final double? snap;
  final Future<void> Function(WidgetTester t, Harness h)? after;
  final Map<String, Object> prefs;
  final List<Override> extra;
}

/// Mid-route between Mlimani City and Mikocheni (the order screen shows the rider on the road); the arrival shot
/// stands at the customer's gate (the merged ring).
const _onTheWay = LocFix(LatLngD(-6.7748, 39.2335), heading: 70, speed: 7, accuracy: 6);
const _atGate = LocFix(LatLngD(-6.7712, 39.2399), heading: 70, speed: 0, accuracy: 6);

Json _job(String fixture, int i) => Map<String, dynamic>.from((fx(fixture)['jobs'] as List)[i] as Map);
final _new = _job('rider_me', 0), _onRoute = _job('rider_me', 1), _arrived = _job('rider_me_arrived', 0);

/// Pump with real time in between, so photos decode (the plain pump never lets image futures finish).
Future<void> settle(WidgetTester t, {int rounds = 8}) async {
  for (var i = 0; i < rounds; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
    await t.pump(const Duration(milliseconds: 120));
  }
}

Future<void> _complete(WidgetTester t, Harness h, {int stage = 3}) async {
  await t.tap(find.byKey(const ValueKey('complete')));
  await settle(t, rounds: 6);
  if (stage < 2) return;
  await t.enterText(find.byType(EditableText).last, '4821');
  await settle(t, rounds: 6);
  if (stage < 3) return;
  await t.tap(find.byKey(const ValueKey('cash-collected')));
  await settle(t, rounds: 6);
  await t.tap(find.byKey(const ValueKey('photo-skip')));
  await settle(t, rounds: 8);
}

/// Maps §4: traffic on the road ahead (Routes speed reading intervals) and the optimised order of two orders' stops.
Json _withTraffic() {
  final me = fx('rider_me');
  final jobs = [for (final j in me['jobs'] as List) Map<String, dynamic>.from(j as Map)];
  jobs[1]['routeTraffic'] = [
    {'from': 0, 'to': 2, 'speed': 'NORMAL'},
    {'from': 2, 'to': 4, 'speed': 'SLOW'},
    {'from': 4, 'to': 5, 'speed': 'TRAFFIC_JAM'},
  ];
  return {...me, 'jobs': jobs};
}

const _streetView = {'available': true, 'panoId': 'P1', 'date': '2024-03', 'heading': 41, 'imageUrl': 'https://api.test/v1/maps/streetview/image?pano=P1&t=x'};

Json _withPlan() {
  final me = fx('rider_me');
  final jobs = me['jobs'] as List;
  String id(int i) => (jobs[i] as Map)['id'] as String;
  final at = DateTime.now();
  String t(int m) => at.add(Duration(minutes: m)).toUtc().toIso8601String();
  return {
    ...me,
    'plan': {
      'source': 'local',
      'totalSeconds': 2700,
      'lateSeconds': 0,
      'stops': [
        {'jobId': id(1), 'number': 'RJ-1041', 'kind': 'dropoff', 'etaAt': t(6), 'area': 'Mikocheni'},
        {'jobId': id(0), 'number': 'RJ-1042', 'kind': 'pickup', 'etaAt': t(19), 'store': 'Room Of Jeans · Masaki'},
        {'jobId': id(0), 'number': 'RJ-1042', 'kind': 'dropoff', 'etaAt': t(34), 'area': 'Oyster Bay'},
      ],
    },
  };
}

final shots = <Shot>[
  const Shot('01-sign-in', '/sign-in', signedIn: false),
  const Shot('02-otp', '/sign-in/otp?phone=%2B255754000101', signedIn: false),
  const Shot('03-gate-pending', '/sign-in/status?code=rider_pending', signedIn: false),
  const Shot('04-gate-suspended', '/sign-in/status?code=rider_suspended&reason=Insurance%20expired%20on%2030%20Nov', signedIn: false),
  const Shot('05-gate-not-rider', '/sign-in/status?code=not_a_rider', signedIn: false),
  // M10 §2: the rider asked to delete their account (offboarding; erased after the final payout).
  const Shot('05b-gate-deletion', '/sign-in/status?code=rider_deletion_requested', signedIn: false),
  Shot(
    '06-update',
    '/update',
    overrides: {
      '/config/public': () => {
        ...fx('config'),
        'riderApp': {...?fx('config').obj('riderApp'), 'minVersion': '9.0.0'},
      },
    },
  ),
  const Shot('07-disclosure', '/disclosure'),
  const Shot('08-home', '/'),
  Shot('09-home-empty', '/', overrides: {'/rider/me': () => fx('rider_me_empty')}),
  Shot('10-home-offline', '/', overrides: {'/rider/me': () => fx('rider_me_offline')}),
  Shot(
    '11-home-offer',
    '/',
    overrides: {
      '/rider/me': () => {...fx('rider_me_empty'), 'pendingOffer': fx('rider_offer')},
    },
  ),
  Shot('12-order-start', '/jobs/${_new['id']}', snap: 1),
  Shot('maps4-1-traffic', '/jobs/${_onRoute['id']}', snap: 0, overrides: {'/rider/me': _withTraffic}),
  Shot('maps4-2-plan', '/', overrides: {'/rider/me': _withPlan}),
  // Maps §6: what the drop-off looks like (Street View Static, when Google has imagery there).
  // Maps §5: in-app guidance (the Navigation SDK view is a stand-in here) with our order card on top.
  Shot('maps5-1-guidance', '/jobs/${_onRoute['id']}/navigate'),
  Shot(
    'maps5-2-guidance-card',
    '/jobs/${_onRoute['id']}/navigate',
    after: (t, h) async {
      await t.tap(find.byKey(const ValueKey('nav-card-toggle')));
      await settle(t);
    },
  ),
  // M10 §5: the location watchdog's warning, and the battery guide for the rider's phone maker.
  Shot(
    'm10-5-1-location-lost',
    '/',
    after: (t, h) async {
      h.container.read(locationWatchProvider.notifier).started(forJob: true, at: DateTime.now().subtract(const Duration(seconds: 90)));
      await t.pump(const Duration(seconds: 6));
    },
  ),
  Shot('m10-5-2-battery-guide-tecno', '/battery', extra: [batteryHelperProvider.overrideWithValue(FakeBattery('TECNO'))]),
  Shot('m10-5-3-battery-guide-samsung-ok', '/battery', extra: [batteryHelperProvider.overrideWithValue(FakeBattery('samsung', ignoring: true))]),
  Shot('maps6-1-streetview', '/jobs/${_onRoute['id']}', snap: 2, overrides: {'/maps/streetview': () => _streetView}),
  Shot('13-order-peek', '/jobs/${_onRoute['id']}', snap: 0),
  Shot('14-order-half', '/jobs/${_onRoute['id']}', snap: 1),
  Shot('15-order-full', '/jobs/${_onRoute['id']}', snap: 2),
  Shot(
    '16-order-arrival',
    '/jobs/${_onRoute['id']}',
    snap: 0,
    here: _atGate,
    after: (t, h) async {
      h.rt.serverSends({'type': 'job.arrived', 'jobId': _onRoute['id'], 'status': 'ARRIVED'});
      await settle(t);
    },
  ),
  Shot('17-order-pin', '/jobs/${_arrived['id']}', snap: 0, overrides: {'/rider/me': () => fx('rider_me_arrived')}, after: (t, h) => _complete(t, h, stage: 1)),
  Shot('18-order-cash', '/jobs/${_arrived['id']}', snap: 0, overrides: {'/rider/me': () => fx('rider_me_arrived')}, after: (t, h) => _complete(t, h, stage: 2)),
  Shot(
    '19-delivered-celebration',
    '/jobs/${_arrived['id']}',
    snap: 0,
    overrides: {
      '/rider/me': () => fx('rider_me_arrived'),
      'POST /rider/jobs/${_arrived['id']}': () => {..._arrived, 'status': 'COMPLETED', 'earning': 2586},
    },
    after: (t, h) => _complete(t, h),
  ),
  const Shot('20-history', '/history'),
  const Shot('21-history-job', '/history/87359460-c931-4fce-8e6b-155a885de926'),
  const Shot('22-delivered', '/delivered'),
  const Shot('23-profile', '/profile'),
  Shot('23b-profile-end', '/profile', after: (t, h) async {
    await t.drag(find.byType(Scrollable).first, const Offset(0, -2000));
    await t.pump(const Duration(milliseconds: 600));
  }),
  // M10 §2: a new Rider terms version → the sheet on a tab screen (never mid-job).
  Shot('29-terms-updated', '/profile', overrides: {
    '/me/legal': () => {
      'pending': [
        {'key': 'riderTerms', 'slug': 'rider-terms', 'title': 'Rider terms', 'version': 2, 'reason': 'updated', 'url': 'https://roomofjeans.co.tz/legal/rider-terms'},
      ],
    },
  }),
  const Shot('24-chat', '/chat/t-1?title=Neema'),
  // M7 — calls in the Rider app: the customer / Room Of Jeans ringing (from a real socket event), a live call, and
  // the "Call in app / Phone call" choice from the order card when in-app calls are on.
  Shot('25-call-incoming', '/jobs/${_onRoute['id']}', snap: 0, after: (t, h) => _ring(t, h, 'customer', 'Neema')),
  Shot('26-call-incoming-staff', '/jobs/${_onRoute['id']}', snap: 0, after: (t, h) => _ring(t, h, 'staff', 'Amina · Room Of Jeans')),
  Shot(
    '27-call-active',
    '/jobs/${_onRoute['id']}',
    snap: 0,
    after: (t, h) async {
      h.container.read(callControllerProvider.notifier).debugShow(CallState(phase: CallPhase.active, id: 'c-1', orderNumber: 'RJ-1042', otherRole: 'customer', otherName: 'Neema', phone: '+255713000999', speaker: true, acceptedAt: DateTime.now().subtract(const Duration(seconds: 47))));
      await settle(t, rounds: 4);
    },
  ),
  Shot(
    '28-call-options',
    '/jobs/${_onRoute['id']}',
    snap: 1,
    overrides: {
      '/config/public': () => {...fx('config'), 'calls': {'provider': 'livekit', 'ringTimeoutSeconds': 30}},
    },
    after: (t, h) async {
      await t.tap(find.bySemanticsLabel('Call customer').first);
      await settle(t, rounds: 6);
    },
  ),
];

Future<void> _ring(WidgetTester t, Harness h, String from, String name) async {
  h.rt.serverSends({'type': 'call.ringing', 'callId': 'c-$from', 'orderId': 'o-1', 'orderNumber': 'RJ-1042', 'to': 'rider', 'from': {'role': from, 'name': name}});
  await settle(t, rounds: 4);
}

void main() {
  setUpAll(loadFonts);

  for (final width in [360.0, 390.0]) {
    for (final scale in [1.0, 1.3]) {
      for (final theme in [ThemeMode.light, ThemeMode.dark]) {
        for (final s in shots.where((s) => _only.isEmpty || _only.any(s.name.startsWith))) {
          final file = '${width.toInt()}-${scale == 1 ? '10' : '13'}-${s.name}-${theme.name}.png';
          testWidgets(file, (t) async {
            phone(t, width: width, height: width == 360 ? 780 : 844, textScale: scale);
            final h = await Harness.create(overrides: s.overrides, signedIn: s.signedIn, prefs: {'sw.theme': theme.name, ...s.prefs}, here: s.here, extra: s.extra);
            h.container.read(splashDoneProvider.notifier).done();
            if (s.snap != null) h.container.read(sheetSnapProvider.notifier).set(s.snap!);
            await h.container.read(configProvider.future);
            final key = GlobalKey();
            await t.pumpWidget(
              UncontrolledProviderScope(
                container: h.container,
                child: RepaintBoundary(key: key, child: const RiderApp()),
              ),
            );
            await t.pump();
            h.container.read(riderRouterProvider).go(s.path);
            await settle(t, rounds: 14);
            await s.after?.call(t, h);
            await settle(t, rounds: 6);
            final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(key));
            await t.runAsync(() async {
              final ui.Image img = await boundary.toImage(pixelRatio: 2);
              final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
              File('${_out.path}/$file').writeAsBytesSync(bytes!.buffer.asUint8List());
            });
            await t.pumpWidget(const SizedBox());
            h.container.dispose();
            await t.pump(const Duration(seconds: 1));
          });
        }
      }
    }
  }
}
