// RIDER_APP_M4 §7 — the Rider app's minimum tests, on the real app (router, screens, state) with the API served
// from fixtures, a fake socket and a fixed location.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/core/geo.dart';
import 'package:roj_flutter/core/location.dart';
import 'package:roj_flutter/ui/splash.dart';
import 'package:roj_flutter/ui/sw_map.dart';
import 'package:roj_rider/app.dart';
import 'package:roj_rider/features/history.dart';
import 'package:roj_rider/features/order.dart' show OrderScreen;
import 'package:roj_rider/features/home.dart';
import 'package:roj_rider/router.dart';
import 'package:roj_rider/state/app_state.dart';
import 'package:roj_rider/state/location_sender.dart';
import 'package:roj_rider/state/rider_state.dart';

import 'support.dart';

Future<Harness> _open(WidgetTester t, String path, {Map<String, Object Function()>? overrides, bool signedIn = true}) async {
  phone(t);
  final h = await Harness.create(overrides: overrides, signedIn: signedIn);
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

Future<void> _enterCode(WidgetTester t, String code) async {
  await t.enterText(find.byType(EditableText).last, code);
  await settle(t, rounds: 8);
}

void main() {
  setUpAll(loadFonts);

  /* ------------------------------------------------------------------ sign-in gate */
  group('sign-in gate', () {
    Future<Harness> verify(WidgetTester t, Object Function() answer) async {
      final h = await _open(t, '/sign-in/otp?phone=%2B255754000101', signedIn: false, overrides: {'POST /auth/otp/verify': answer});
      // SignedIn(null): restored, not signed in — the OTP page is reachable.
      expect(find.text('Enter the code'), findsWidgets);
      await _enterCode(t, '123456');
      return h;
    }

    testWidgets('an approved rider signs in with a rider-scoped session and lands on Home', (t) async {
      final h = await verify(
        t,
        () => {
          'accessToken': 'a',
          'refreshToken': 'r',
          'sessionId': 's',
          'user': {'id': 'u1', 'name': 'Juma Mwinyi', 'isRider': true},
        },
      );
      await settle(t, rounds: 10);
      final sent = h.api.posts.firstWhere((p) => p.$1 == '/auth/otp/verify').$2 as Map;
      expect(sent['app'], 'rider');
      expect(find.text('Assigned to you'), findsOneWidget);
      await _close(t, h);
    });

    testWidgets('pending → "Waiting for approval" with a support contact', (t) async {
      final h = await verify(t, () => throw ApiException(403, 'rider_pending', 'Your rider account is waiting for approval'));
      expect(find.text('Waiting for approval'), findsOneWidget);
      expect(find.text('Contact support'), findsOneWidget);
      await t.tap(find.text('Contact support'));
      await settle(t, rounds: 2);
      expect(h.launcher.launched, contains('tel:+255754100000'));
      await _close(t, h);
    });

    testWidgets('suspended → the reason', (t) async {
      final h = await verify(t, () => throw ApiException(403, 'rider_suspended', 'Your rider account is suspended', {'reason': 'Expired licence'}));
      expect(find.text('Your rider account is paused'), findsOneWidget);
      expect(find.text('Reason: Expired licence'), findsOneWidget);
      await _close(t, h);
    });

    testWidgets("not a rider → \"This number isn't registered as a rider\"", (t) async {
      final h = await verify(t, () => throw ApiException(403, 'not_a_rider', "This number isn't registered as a rider"));
      expect(find.text("This number isn't registered as a rider"), findsOneWidget);
      expect(find.text('Contact support'), findsOneWidget);
      await _close(t, h);
    });
  });

  /* ------------------------------------------------------------------ Home + realtime */
  test('latest and nearest sort by assignment and next stop without hiding unknown distances', () {
    const here = LatLngD(-6.75, 39.27);
    final jobs = <Json>[
      {'id': 'missing'},
      {'id': 'pickup', 'status': 'ACCEPTED', 'store': {'location': {'lat': -6.70, 'lng': 39.27}}, 'createdAt': '2026-01-02'},
      {'id': 'customer', 'status': 'EN_ROUTE', 'dropoff': {'location': {'lat': -6.751, 'lng': 39.27}}, 'timeline': {'accepted': '2026-02-01'}},
    ];
    List<String> ids(JobSort sort, LatLngD? point) => sortedJobs(jobs, sort, point).map((j) => j.str('id')).toList();
    expect(ids(JobSort.closest, here), ['customer', 'pickup', 'missing']);
    expect(ids(JobSort.latest, null), ['customer', 'pickup', 'missing']);
    expect(ids(JobSort.closest, null), ids(JobSort.all, here));
    expect(jobs.first['id'], 'missing');
  });

  testWidgets('assigned orders show sort options and a wrapping store name', (t) async {
    final me = fx('rider_me');
    final job = (me['jobs'] as List).first as Map;
    const store = 'Room of Jeans Dar es Salaam Mikocheni Branch Main Store and Collection Point';
    job['store']['name'] = store;
    final h = await _open(t, '/', overrides: {'/rider/me': () => me});
    for (final label in ['Latest', 'Close to you', 'All']) {
      await t.tap(find.text(label));
      await settle(t);
    }
    expect(t.widget<Text>(find.text(store).first).maxLines, isNull);
    await _close(t, h);
  });

  testWidgets('Home reacts to job.assigned from the socket: the card slides in with the alert', (t) async {
    var me = fx('rider_me_empty');
    final h = await _open(t, '/', overrides: {'/rider/me': () => me});
    expect(find.text('No deliveries yet'), findsOneWidget);
    final job = (fx('rider_me')['jobs'] as List).first as Map<String, dynamic>;
    me = fx('rider_me'); // the server now holds it too
    h.rt.serverSends({'type': 'job.assigned', 'jobId': job['id'], 'job': job});
    await settle(t);
    expect(find.text('No deliveries yet'), findsNothing);
    expect(find.text(job['orderNumber'] as String), findsOneWidget);
    expect(h.container.read(assignmentAlertProvider).played, 1);
    await _close(t, h);
  });

  testWidgets('refresh finds a missed delivery once and its alert opens the order', (t) async {
    var me = fx('rider_me_empty');
    final h = await _open(t, '/', overrides: {'/rider/me': () => me});
    me = fx('rider_me');
    final rider = h.container.read(riderProvider.notifier);
    await rider.refresh();
    await rider.refresh();
    await settle(t);
    expect(h.container.read(assignmentAlertProvider).played, 1);
    final id = h.container.read(riderProvider).requireValue.jobs.first.str('id');
    await t.tap(find.byKey(const ValueKey('new-delivery')));
    await settle(t);
    expect(h.container.read(riderProvider).requireValue.fresh.contains(id), isFalse);
    expect(t.widget<OrderScreen>(find.byType(OrderScreen)).jobId, id);
    await _close(t, h);
  });

  /* ------------------------------------------------------------------ order sheet */
  testWidgets('order sheet snaps peek / half / full, remembers it, and the map tap minimises it', (t) async {
    final id = ((fx('rider_me')['jobs'] as List)[1] as Map)['id'];
    final h = await _open(t, '/jobs/$id');
    expect(h.container.read(sheetSnapProvider), anyOf(isNull, 1));
    // Drag up → full
    await t.fling(find.text('Deliver to Neema'), const Offset(0, -500), 2000);
    await settle(t);
    expect(h.container.read(sheetSnapProvider), 2);
    expect(find.text('TIMELINE'), findsOneWidget);
    // Tap the map → peek; the "Show details" chip appears and brings it back to half.
    await t.tapAt(const Offset(330, 58)); // above the full sheet
    await settle(t);
    expect(h.container.read(sheetSnapProvider), 0);
    await t.tap(find.byKey(const ValueKey('show-details')));
    await settle(t);
    expect(h.container.read(sheetSnapProvider), 1);
    await _close(t, h);
  });

  testWidgets('order map frames store, rider and client above the sheet per snap; a pan offers Re-centre', (t) async {
    final id = ((fx('rider_me')['jobs'] as List)[1] as Map)['id'];
    final h = await _open(t, '/jobs/$id');
    final screen = t.view.physicalSize / t.view.devicePixelRatio;
    List<Offset> pins() => find.byType(MapPin).evaluate().map((e) => t.getCenter(find.byWidget(e.widget))).toList();
    // Half: every pin sits in the map space above the sheet, and the trip fills the frame (not a tiny cluster).
    var p = pins();
    expect(p.length, greaterThanOrEqualTo(2));
    final halfTop = screen.height * (1 - 0.52);
    for (final o in p) {
      expect(o.dy, lessThan(halfTop), reason: 'pin hidden under the half sheet');
      expect(o.dy, greaterThan(0));
    }
    final xs = p.map((o) => o.dx), ys = p.map((o) => o.dy);
    final spreadX = xs.reduce((a, b) => a > b ? a : b) - xs.reduce((a, b) => a < b ? a : b);
    expect(spreadX, greaterThan(screen.width * 0.4), reason: 'markers clustered: camera too far out');
    final halfLowest = ys.reduce((a, b) => a > b ? a : b);
    // Peek: the camera re-frames into the larger map area (pins move down with it).
    await t.tapAt(const Offset(330, 120));
    await settle(t);
    await t.pump(const Duration(milliseconds: 600));
    expect(h.container.read(sheetSnapProvider), 0);
    final peekLowest = pins().map((o) => o.dy).reduce((a, b) => a > b ? a : b);
    expect(peekLowest, greaterThan(halfLowest + 40));
    expect(t.getTopLeft(find.text('Deliver to Neema')).dy, greaterThan(peekLowest));
    // A pan stops following; Re-centre brings the fitted frame back.
    expect(find.byKey(const ValueKey('recentre')), findsNothing);
    await t.dragFrom(const Offset(200, 260), const Offset(90, 60));
    await t.pump(const Duration(milliseconds: 600));
    expect(find.byKey(const ValueKey('recentre')), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('recentre')));
    await t.pump(const Duration(milliseconds: 600));
    expect(find.byKey(const ValueKey('recentre')), findsNothing);
    await _close(t, h);
  });

  testWidgets('slide to Start: a short drag springs back, a full slide starts the delivery', (t) async {
    final id = ((fx('rider_me')['jobs'] as List)[0] as Map)['id'];
    final h = await _open(
      t,
      '/jobs/$id',
      overrides: {
        'POST /rider/jobs/$id': () => {...(fx('rider_me')['jobs'] as List)[0] as Map<String, dynamic>, 'status': 'STARTED'},
      },
    );
    final knob = find.byKey(const ValueKey('slide-knob'));
    expect(knob, findsOneWidget);
    await t.drag(knob, const Offset(60, 0));
    await settle(t);
    expect(h.api.posts.where((p) => p.$1 == '/rider/jobs/$id'), isEmpty);
    await t.drag(knob, const Offset(400, 0));
    await settle(t);
    final sent = h.api.posts.lastWhere((p) => p.$1 == '/rider/jobs/$id').$2 as Map;
    expect(sent['step'], 'STARTED');
    // Maps §5: Start opens in-app guidance to the store; its card holds the next step.
    expect(find.byKey(const ValueKey('fake-nav-view')), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('nav-card-toggle')));
    await settle(t);
    expect(find.text('Arrived at store'), findsOneWidget);
    await _close(t, h);
  });

  testWidgets('arrival banner on job.arrived; Call (calls off) opens the dialer (tel:) and logs it', (t) async {
    final id = ((fx('rider_me')['jobs'] as List)[1] as Map)['id'];
    final h = await _open(t, '/jobs/$id');
    h.rt.serverSends({'type': 'job.arrived', 'jobId': id, 'status': 'ARRIVED'});
    await settle(t);
    expect(find.text('Order arrived — call +255 71• ••• 999'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('arrival-call')));
    await settle(t, rounds: 2);
    expect(h.launcher.launched, ['tel:+255713000999']);
    // M7: the call is logged on the order (calls are disabled in this config, so it's a native call).
    final call = h.api.posts.lastWhere((p) => p.$1 == '/calls').$2 as Map;
    expect(call['to'], 'customer');
    expect(call['mode'], 'native');
    await t.tap(find.bySemanticsLabel('Dismiss'));
    await settle(t);
    expect(find.textContaining('Order arrived'), findsNothing);
    await _close(t, h);
  });

  testWidgets('complete: PIN → cash confirmation → (skipped) photo → COMPLETED', (t) async {
    final arrived = (fx('rider_me_arrived')['jobs'] as List).first as Map<String, dynamic>;
    final id = arrived['id'];
    final h = await _open(
      t,
      '/jobs/$id',
      overrides: {
        '/rider/me': () => fx('rider_me_arrived'),
        'POST /rider/jobs/$id': () => {...arrived, 'status': 'COMPLETED'},
      },
    );
    await t.tap(find.byKey(const ValueKey('complete')));
    await settle(t);
    expect(find.text('Enter delivery PIN'), findsOneWidget);
    await _enterCode(t, '4821');
    expect(find.text('Collect TZS 210,000'), findsWidgets);
    await t.tap(find.byKey(const ValueKey('cash-collected')));
    await settle(t);
    await t.tap(find.byKey(const ValueKey('photo-skip')));
    await settle(t);
    final sent = h.api.posts.lastWhere((p) => p.$1 == '/rider/jobs/$id').$2 as Map;
    expect(sent['step'], 'COMPLETED');
    expect(sent['pin'], '4821');
    expect(sent['cashCollected'], true);
    expect(sent.containsKey('photoMediaId'), isFalse);
    await _close(t, h);
  });

  /* ------------------------------------------------------------------ history */
  testWidgets('order chat: role labels, trip events, pins, quick replies, location share, typing, read-only', (t) async {
    final sem = t.ensureSemantics();
    final h = await _open(t, '/chat/t-1?title=Neema');
    // Three parties with their role labels; trip events as centred lines; the customer's pin as a card.
    expect(find.bySemanticsLabel(RegExp('Neema, Customer')), findsWidgets);
    expect(find.bySemanticsLabel(RegExp('Amina, Room Of Jeans')), findsOneWidget);
    expect(find.text('Juma is delivering this order'), findsOneWidget);
    expect(find.text('Amina from Room Of Jeans joined'), findsOneWidget);
    expect(find.text('Blue gate, Mikocheni B'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('chat-location')));
    await settle(t, rounds: 2);
    expect(h.launcher.launched.last, contains('query=-6.7712,39.2399'));
    // Someone else typing shows their name in their colour.
    h.rt.serverSends({'type': 'chat.typing', 'threadId': 't-1', 'by': 'customer', 'name': 'Neema'});
    await settle(t, rounds: 2);
    expect(find.textContaining('typing'), findsOneWidget);
    // A quick reply sends at once; Share my location sends a pin from the device's fix.
    await t.tap(find.byKey(const ValueKey('quick-chat.quick.outside')));
    await settle(t, rounds: 3);
    final sent = h.api.posts.where((p) => p.$1 == '/chat/threads/t-1/messages').map((p) => p.$2 as Map).toList();
    expect(sent.last['body'], "I'm outside");
    await t.tap(find.byKey(const ValueKey('chat-share-location')));
    await settle(t, rounds: 4);
    final pin = h.api.posts.where((p) => p.$1 == '/chat/threads/t-1/messages').last.$2 as Map;
    expect((pin['location'] as Map)['lat'], LocationService.testFix.point.lat);
    await _close(t, h);

    // After the window closes the chat is read-only: no composer, the closed line instead.
    final closed = await _open(
      t,
      '/chat/t-1?title=Neema',
      overrides: {
        '/chat/threads/t-1/messages': () => {
          ...fx('chat'),
          'thread': {...(fx('chat')['thread'] as Map), 'canReply': false, 'window': {'open': false, 'closesAt': '2026-12-12T08:30:00+00:00'}},
        },
      },
    );
    expect(find.text('This chat closed after the delivery. Use Help on the order to reach us.'), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-share-location')), findsNothing);
    await _close(t, closed);
    sem.dispose();
  });

  testWidgets('History replay: the scrubber moves the rider along the recorded trip', (t) async {
    final h = await _open(t, '/history/87359460-c931-4fce-8e6b-155a885de926');
    final replay = t.state<RouteReplayState>(find.byType(RouteReplay));
    final last = replay.index;
    expect(last, greaterThan(10));
    await t.drag(find.byKey(const ValueKey('replay-scrubber')), const Offset(-2000, 0));
    await settle(t, rounds: 3);
    expect(replay.index, 0);
    final box = t.getRect(find.byKey(const ValueKey('replay-scrubber')));
    await t.tapAt(Offset(box.left + box.width * 0.4, box.center.dy));
    await settle(t, rounds: 3);
    expect(replay.index, inExclusiveRange(0, last));
    await _close(t, h);
  });

  /* ------------------------------------------------------------------ location sender */
  group('location sender', () {
    LocFix at(double lat, {double speed = 6}) => LocFix(LatLngD(lat, 39.2), speed: speed, heading: 90, accuracy: 8);

    test('throttles: every 3 s moving, 15 s idle, doubled below 20 % battery', () {
      var now = DateTime(2026, 12, 10, 8);
      final sent = <Map<String, dynamic>>[];
      final s = LocationSender(
        sendSocket: (f) {
          sent.add(f);
          return true;
        },
        postBatch: (_) async {},
        clock: () => now,
      );
      expect(s.onFix(at(1)), isTrue);
      now = now.add(const Duration(seconds: 2));
      expect(s.onFix(at(2)), isFalse, reason: 'moving: 3 s between fixes');
      now = now.add(const Duration(seconds: 1));
      expect(s.onFix(at(3)), isTrue);
      now = now.add(const Duration(seconds: 10));
      expect(s.onFix(at(4, speed: 0)), isFalse, reason: 'idle: 15 s');
      now = now.add(const Duration(seconds: 5));
      expect(s.onFix(at(5, speed: 0)), isTrue);
      now = now.add(const Duration(seconds: 4));
      expect(s.onFix(at(6), battery: 0.15), isFalse, reason: 'low battery: 6 s while moving');
      now = now.add(const Duration(seconds: 2));
      expect(s.onFix(at(7), battery: 0.15), isTrue);
      expect(sent.length, 4);
      expect(sent.last['battery'], 0.15);
      expect(LocationSender.distanceFilter, 8);
    });

    test('offline: fixes queue in order, replay over the socket when it returns, else HTTP batches', () async {
      var now = DateTime(2026, 12, 10, 8);
      var up = false;
      final socket = <double>[];
      final batches = <List<double>>[];
      var httpUp = false;
      final s = LocationSender(
        sendSocket: (f) {
          if (up) socket.add(f['lat'] as double);
          return up;
        },
        postBatch: (pts) async {
          if (!httpUp) throw ApiException(0, 'offline', 'offline');
          batches.add([for (final p in pts) p['lat'] as double]);
        },
        clock: () => now,
      );
      for (var i = 1; i <= 3; i++) {
        s.onFix(at(i.toDouble()));
        now = now.add(const Duration(seconds: 3));
      }
      await Future<void>.delayed(Duration.zero);
      await s.flush();
      expect(s.queued.map((f) => f['lat']), [1, 2, 3], reason: 'kept, oldest first, while everything is down');
      up = true;
      s.onFix(at(4));
      await Future<void>.delayed(Duration.zero);
      expect(socket, [1, 2, 3, 4], reason: 'the queue replays before the new fix');
      expect(s.queued, isEmpty);
      // Socket down for long: HTTP batches of ≤ 20 once the network answers.
      up = false;
      for (var i = 0; i < 25; i++) {
        now = now.add(const Duration(seconds: 3));
        s.onFix(at(100.0 + i));
      }
      await Future<void>.delayed(Duration.zero); // let the failed background attempt finish
      httpUp = true;
      now = now.add(const Duration(seconds: 11));
      await s.flush();
      expect(batches.map((b) => b.length), [20, 5]);
      expect(batches.first.first, 100);
      expect(s.queued, isEmpty);
    });
  });
}
