// M10 §5 — field reliability: the full-width "We can't see your location" warning (60 s without a fix during a
// delivery, or the server saying so), and the battery-optimisation guide with steps for the rider's phone maker.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:roj_flutter/ui/splash.dart';
import 'package:roj_rider/app.dart';
import 'package:roj_rider/features/battery.dart';
import 'package:roj_rider/router.dart';
import 'package:roj_rider/state/location_watch.dart';

import 'support.dart';

Future<Harness> _open(WidgetTester t, String path, {FakeBattery? battery, String locale = 'en'}) async {
  phone(t);
  final h = await Harness.create(locale: locale, extra: [if (battery != null) batteryHelperProvider.overrideWithValue(battery)]);
  h.container.read(splashDoneProvider.notifier).done();
  await t.pumpWidget(UncontrolledProviderScope(container: h.container, child: const RiderApp()));
  await t.pump();
  h.container.read(riderRouterProvider).go(path);
  await settle(t);
  return h;
}

Future<void> _close(WidgetTester t, Harness h) async {
  await t.pumpWidget(const SizedBox());
  h.container.dispose();
  await t.pump(const Duration(seconds: 1));
}

void main() {
  group('the 60 s rule', () {
    final t0 = DateTime(2026, 12, 12, 10);
    test('only during a delivery, measured from the last fix (or from when sharing started)', () {
      expect(LocationWatch(since: t0, forJob: false).lostAt(t0.add(const Duration(minutes: 5))), isFalse);
      expect(LocationWatch(since: t0, forJob: true).lostAt(t0.add(const Duration(seconds: 59))), isFalse);
      expect(LocationWatch(since: t0, forJob: true).lostAt(t0.add(const Duration(seconds: 61))), isTrue);
      expect(LocationWatch(since: t0, lastFix: t0.add(const Duration(seconds: 50)), forJob: true).lostAt(t0.add(const Duration(seconds: 100))), isFalse);
      expect(LocationWatch(since: t0, lastFix: t0, forJob: true, serverLost: true).lostAt(t0), isTrue);
      expect(const LocationWatch().lostAt(t0), isFalse);
    });
  });

  test('phone families', () {
    expect(familyOf('TECNO MOBILE LIMITED', 'TECNO'), PhoneFamily.transsion);
    expect(familyOf('INFINIX MOBILITY LIMITED', 'Infinix'), PhoneFamily.transsion);
    expect(familyOf('itel', 'itel'), PhoneFamily.transsion);
    expect(familyOf('Xiaomi', 'Redmi'), PhoneFamily.xiaomi);
    expect(familyOf('samsung', 'samsung'), PhoneFamily.samsung);
    expect(familyOf('realme', 'realme'), PhoneFamily.oppo);
    expect(familyOf('Google', 'google'), PhoneFamily.other);
  });

  testWidgets('no fix for a minute during a delivery: a full-width warning; the next fix clears it', (t) async {
    final h = await _open(t, '/');
    final watch = h.container.read(locationWatchProvider.notifier);
    expect(find.byKey(const ValueKey('location-lost')), findsNothing);
    watch.started(forJob: true, at: DateTime.now().subtract(const Duration(seconds: 90)));
    await t.pump(const Duration(seconds: 6));
    expect(find.byKey(const ValueKey('location-lost')), findsOneWidget);
    expect(find.text("We can't see your location"), findsOneWidget);
    watch.fix();
    await t.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const ValueKey('location-lost')), findsNothing);
    await _close(t, h);
  });

  testWidgets('the server saying it lost us shows the warning too', (t) async {
    final h = await _open(t, '/');
    h.container.read(locationWatchProvider.notifier).started(forJob: true);
    h.rt.serverSends({'type': 'job.location_lost', 'jobId': 'j1'});
    await t.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('location-lost')), findsOneWidget);
    await _close(t, h);
  });

  testWidgets('battery guide: Tecno steps, the system dialog, then the maker screen', (t) async {
    final b = FakeBattery('TECNO');
    final h = await _open(t, '/battery', battery: b);
    expect(find.text('On your Tecno'), findsOneWidget);
    expect(find.textContaining('Phone Master'), findsOneWidget);
    expect(find.byKey(const ValueKey('battery-restricted')), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('battery-allow')));
    await settle(t);
    expect(b.asks, 1);
    expect(find.byKey(const ValueKey('battery-ok')), findsOneWidget);
    await t.ensureVisible(find.byKey(const ValueKey('battery-vendor')));
    await t.tap(find.byKey(const ValueKey('battery-vendor')));
    await t.pump();
    expect(b.vendorOpens, 1);
    await _close(t, h);
  });

  testWidgets('battery guide in Swahili on a Samsung', (t) async {
    final h = await _open(t, '/battery', battery: FakeBattery('samsung'), locale: 'sw');
    expect(find.text('Kwenye Samsung yako'), findsOneWidget);
    expect(find.textContaining('Never sleeping apps'), findsOneWidget);
    await _close(t, h);
  });

  testWidgets('Home shows the battery card only while battery saving can stop the app', (t) async {
    final b = FakeBattery('Xiaomi');
    final h = await _open(t, '/', battery: b);
    expect(find.byKey(const ValueKey('battery-card')), findsOneWidget);
    await _close(t, h);
    final h2 = await _open(t, '/', battery: FakeBattery('Xiaomi', ignoring: true));
    expect(find.byKey(const ValueKey('battery-card')), findsNothing);
    await _close(t, h2);
  });
}
