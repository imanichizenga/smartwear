// Maps §5 — in-app turn-by-turn with a fake navigator: Start → guidance to the store, the order card over the
// guidance view, the SDK's arrival reported to the server, the server's ARRIVED ending guidance, and the fallback to
// the external maps app when the SDK can't start (or in-app navigation is switched off).
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/ui/splash.dart';
import 'package:roj_rider/app.dart';
import 'package:roj_rider/features/navigation.dart';
import 'package:roj_rider/router.dart';

import 'support.dart';

Future<Harness> _open(WidgetTester t, String path, {Map<String, Object Function()>? overrides}) async {
  phone(t);
  final h = await Harness.create(overrides: overrides);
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

Json _job(int i) => Map<String, dynamic>.from((fx('rider_me')['jobs'] as List)[i] as Map);

List<Object?> _navPosts(Harness h, String id) => [for (final p in h.api.posts) if (p.$1 == '/rider/jobs/$id/navigation') p.$2];

String _ll(Map<String, dynamic>? place) {
  final l = place!['location'] as Map;
  return '${(l['lat'] as num).toStringAsFixed(4)},${(l['lng'] as num).toStringAsFixed(4)}';
}

void main() {
  setUpAll(loadFonts);

  testWidgets('slide to Start opens guidance to the store with our order card on top', (t) async {
    final job = _job(0);
    final id = job.str('id');
    var me = fx('rider_me');
    final h = await _open(t, '/jobs/$id', overrides: {
      '/rider/me': () => me,
      'POST /rider/jobs/$id': () {
        me = fx('rider_me');
        ((me['jobs'] as List)[0] as Map)['status'] = 'STARTED';
        return {...job, 'status': 'STARTED'};
      },
    });
    await t.drag(find.byKey(const ValueKey('slide-knob')), const Offset(400, 0));
    await settle(t, rounds: 16);
    expect(find.byKey(const ValueKey('fake-nav-view')), findsOneWidget);
    expect(h.nav.calls.first, 'start:${_ll(job.obj('store'))}|voice=true');
    expect(_navPosts(h, id), [
      {'event': 'started', 'mode': 'in_app'},
    ]);
    // Folded: one line. Open: the next step, Open in Maps, voice and exit.
    expect(find.text('Arrived at store'), findsNothing);
    await t.tap(find.byKey(const ValueKey('nav-card-toggle')));
    await settle(t);
    expect(find.text('Arrived at store'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('nav-voice')));
    await settle(t, rounds: 2);
    expect(h.nav.calls, contains('voice:false'));
    await t.tap(find.byKey(const ValueKey('open-in-maps')));
    await settle(t, rounds: 4);
    expect(h.launcher.launched.single, startsWith('google.navigation:q='));
    expect(_navPosts(h, id).last, {'event': 'started', 'mode': 'external'});
    await t.tap(find.byKey(const ValueKey('nav-exit')));
    await settle(t);
    expect(find.byKey(const ValueKey('fake-nav-view')), findsNothing);
    expect(h.nav.calls, contains('stop'));
    await _close(t, h);
  });

  testWidgets('to the customer: the SDK arrival is reported; the server ARRIVED ends guidance', (t) async {
    final job = _job(1);
    final id = job.str('id');
    var me = fx('rider_me');
    final h = await _open(t, '/jobs/$id', overrides: {'/rider/me': () => me});
    await t.tap(find.byKey(const ValueKey('navigate')));
    await settle(t, rounds: 16);
    expect(find.byKey(const ValueKey('fake-nav-view')), findsOneWidget);
    expect(h.nav.calls.first, 'start:${_ll(job.obj('dropoff'))}|voice=true');
    h.nav.arrive();
    await settle(t, rounds: 4);
    expect(_navPosts(h, id), [
      {'event': 'started', 'mode': 'in_app'},
      {'event': 'arrived', 'mode': 'in_app'},
    ]);
    // ARRIVED is still the server's decision.
    me = fx('rider_me_arrived');
    h.rt.serverSends({'type': 'job.arrived', 'jobId': id, 'status': 'ARRIVED'});
    await settle(t, rounds: 16);
    expect(find.byKey(const ValueKey('fake-nav-view')), findsNothing);
    expect(find.byKey(const ValueKey('complete')), findsOneWidget);
    await _close(t, h);
  });

  testWidgets('when the SDK cannot start, the rider is sent to the maps app', (t) async {
    final id = _job(1).str('id');
    final h = await _open(t, '/jobs/$id');
    h.nav.result = NavStart.unavailable;
    await t.tap(find.byKey(const ValueKey('navigate')));
    await settle(t, rounds: 16);
    expect(find.text('In-app navigation isn’t available on this phone. Opening Maps.'), findsOneWidget);
    expect(find.byKey(const ValueKey('fake-nav-view')), findsNothing);
    expect(h.launcher.launched.single, startsWith('google.navigation:q='));
    expect(_navPosts(h, id), [
      {'event': 'started', 'mode': 'external'},
    ]);
    await _close(t, h);
  });

  testWidgets('declined terms fall back too, and Open in Maps stays on the order sheet', (t) async {
    final id = _job(1).str('id');
    final h = await _open(t, '/jobs/$id');
    h.nav.result = NavStart.termsDeclined;
    await t.tap(find.byKey(const ValueKey('navigate')));
    await settle(t, rounds: 16);
    expect(find.text('Navigation terms not accepted. Opening Maps instead.'), findsOneWidget);
    expect(h.launcher.launched, hasLength(1));
    await t.tap(find.byKey(const ValueKey('open-in-maps')));
    await settle(t, rounds: 4);
    expect(h.launcher.launched, hasLength(2));
    await _close(t, h);
  });

  testWidgets('an unhandled native intent falls back to browser directions and reports launch failure', (t) async {
    final id = _job(1).str('id');
    final cfg = fx('config');
    (cfg['riderApp'] as Map)['inAppNavigation'] = false;
    final h = await _open(t, '/jobs/$id', overrides: {'/config/public': () => cfg});
    h.launcher.handles = (url) => url.startsWith('https://');
    await t.tap(find.byKey(const ValueKey('navigate')));
    await settle(t);
    expect(h.launcher.launched, [startsWith('google.navigation:'), startsWith('https://')]);
    h.launcher.handles = (_) => false;
    await t.tap(find.byKey(const ValueKey('navigate')));
    await settle(t);
    expect(find.text('Could not open directions. Check that a maps app or browser is available.'), findsOneWidget);
    expect(_navPosts(h, id), hasLength(1));
    await _close(t, h);
  });

  testWidgets('with in-app navigation off, Navigate opens the maps app directly', (t) async {
    final id = _job(1).str('id');
    final cfg = fx('config');
    (cfg['riderApp'] as Map)['inAppNavigation'] = false;
    final h = await _open(t, '/jobs/$id', overrides: {'/config/public': () => cfg});
    expect(find.byKey(const ValueKey('open-in-maps')), findsNothing);
    await t.tap(find.byKey(const ValueKey('navigate')));
    await settle(t, rounds: 6);
    expect(h.nav.calls, isEmpty);
    expect(h.launcher.launched.single, startsWith('google.navigation:q='));
    await _close(t, h);
  });
}
