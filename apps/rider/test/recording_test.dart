// A full simulated delivery done in the Rider app, captured frame by frame (no emulator in CI or the dev container,
// so this is a rendered frame sequence, not a device screen recording). The API and the socket are the test fakes
// fed with the server's exact JSON; the "server" below plays dispatch and the customer side.
//
//   REC=1 flutter test test/recording_test.dart
//   python3 tool/make_recording.py      → docs/screenshots/rider/delivery-recording.webp
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/core/geo.dart';
import 'package:roj_flutter/core/location.dart';
import 'package:roj_flutter/ui/splash.dart';
import 'package:roj_rider/app.dart';
import 'package:roj_rider/router.dart';
import 'package:roj_rider/state/app_state.dart';

import 'support.dart' hide settle;

final _out = Directory('$root/build/recording');

void main() {
  setUpAll(loadFonts);

  testWidgets('a full delivery in the Rider app, frame by frame', (t) async {
    if (Platform.environment['REC'] != '1') return; // only on demand: it writes ~80 PNGs
    if (_out.existsSync()) _out.deleteSync(recursive: true);
    _out.createSync(recursive: true);

    phone(t, width: 390, height: 844);
    final base = Map<String, dynamic>.from((fx('rider_me')['jobs'] as List)[1] as Map);
    final id = base['id'] as String;
    final store = LatLngD(-6.7722, 39.2216); // Mlimani City
    final gate = LatLngD(-6.7712, 39.2399); // the customer's gate
    final toClient = decodePolyline(base['route'] as String);

    // The "server": what /rider/me and step POSTs answer right now.
    var status = 'ACCEPTED';
    Json job() => {...base, 'status': status, 'routeLeg': status == 'ACCEPTED' || status == 'STARTED' ? 'to_store' : 'to_client', 'nextStep': null};
    var jobs = <Json>[];
    final me = fx('rider_me_empty');
    final loc = DrivenLoc(LocFix(LatLngD(-6.7790, 39.2150), heading: 40, speed: 0, accuracy: 6));
    final h = await Harness.create(
      loc: loc,
      overrides: {
        '/rider/me': () => {...me, 'jobs': jobs},
        'POST /rider/jobs/$id': () => job(),
      },
    );
    h.container.read(splashDoneProvider.notifier).done();
    h.container.read(sheetSnapProvider.notifier).set(1);
    final key = GlobalKey();
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: h.container,
        child: RepaintBoundary(key: key, child: const RiderApp()),
      ),
    );
    await t.pump();

    var n = 0;
    final durations = <int>[];
    Future<void> frame({int ms = 400, int pumps = 1}) async {
      for (var i = 0; i < pumps; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
        await t.pump(const Duration(milliseconds: 120));
      }
      final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(key));
      await t.runAsync(() async {
        final ui.Image img = await boundary.toImage(pixelRatio: 1.5);
        final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
        File('${_out.path}/f${(n++).toString().padLeft(3, '0')}.png').writeAsBytesSync(bytes!.buffer.asUint8List());
      });
      durations.add(ms);
    }

    Future<void> ride(LatLngD from, LatLngD to, {int steps = 8}) async {
      for (var i = 1; i <= steps; i++) {
        final f = i / steps;
        final p = LatLngD(from.lat + (to.lat - from.lat) * f, from.lng + (to.lng - from.lng) * f);
        loc.move(LocFix(p, heading: bearingDeg(from, to), speed: 7, accuracy: 6));
        await frame(ms: 260, pumps: 2);
      }
    }

    Future<void> rideAlong(List<LatLngD> pts) async {
      for (var i = 1; i < pts.length; i++) {
        await ride(pts[i - 1], pts[i], steps: 3);
      }
    }

    // 1 — Home, online, waiting.
    h.container.read(riderRouterProvider).go('/');
    await frame(ms: 1200, pumps: 10);

    // 2 — Dispatch assigns an order: the card slides in with the assignment sound.
    jobs = [job()];
    h.rt.serverSends({'type': 'job.assigned', 'jobId': id, 'job': job()});
    for (var i = 0; i < 4; i++) {
      await frame(ms: 220, pumps: 1);
    }
    await frame(ms: 1200, pumps: 6);

    // 3 — Open it: map, route to the store, half sheet.
    await t.tap(find.byKey(ValueKey('job-$id')));
    await frame(ms: 1500, pumps: 10);

    // 4 — Slide to start, in view.
    final knob = find.byKey(const ValueKey('slide-knob'));
    final g = await t.startGesture(t.getCenter(knob));
    for (var i = 0; i < 6; i++) {
      await g.moveBy(const Offset(50, 0));
      await frame(ms: 120);
    }
    status = 'STARTED';
    jobs = [job()];
    await g.up();
    await frame(ms: 900, pumps: 6);

    // 5 — Ride to the store.
    await ride(loc.fix.point, store, steps: 8);
    status = 'AT_STORE';
    jobs = [job()];
    await t.tap(find.text('Arrived at store'));
    await frame(ms: 1000, pumps: 6);

    // 6 — Picked up: the route switches to the customer.
    status = 'EN_ROUTE';
    jobs = [job()];
    await t.tap(find.text('Picked up'));
    await frame(ms: 1000, pumps: 6);

    // 7 — Ride the route to the customer's gate.
    await rideAlong([store, ...toClient.skip(1), gate]);

    // 8 — The server's arrival rule fires: banner with Call / Phone call / Chat.
    status = 'ARRIVED';
    jobs = [job()];
    h.rt.serverSends({'type': 'job.arrived', 'jobId': id, 'status': 'ARRIVED'});
    await frame(ms: 2200, pumps: 8);
    await t.tap(find.byKey(const ValueKey('arrival-close')));
    await frame(ms: 500, pumps: 4);

    // 9 — Complete: PIN → cash → (skip) photo → delivered.
    await t.tap(find.byKey(const ValueKey('complete')));
    await frame(ms: 900, pumps: 6);
    for (final d in '4821'.split('')) {
      await t.enterText(find.byType(EditableText).last, '${(t.widget<EditableText>(find.byType(EditableText).last).controller.text)}$d');
      await frame(ms: 220, pumps: 1);
    }
    await frame(ms: 700, pumps: 5);
    await t.tap(find.byKey(const ValueKey('cash-collected')));
    await frame(ms: 900, pumps: 5);
    status = 'COMPLETED';
    jobs = [];
    await t.tap(find.byKey(const ValueKey('photo-skip')));
    await frame(ms: 2600, pumps: 10);

    File('${_out.path}/durations.json').writeAsStringSync(jsonEncode(durations));
    await t.pumpWidget(const SizedBox());
    h.container.dispose();
    await t.pump(const Duration(seconds: 1));
  });
}
