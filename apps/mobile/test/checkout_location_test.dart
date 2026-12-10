// Milestone 2 — map-mode checkout: the location is detected (coarse → refined to ≤ 30 m or 8 s), auto-confirmed when
// accurate (still editable), otherwise the confirm-pin sheet opens with an accuracy ring; a nearby saved place is
// offered first; the nearest store is named with distance and ETA; out of range offers pickup.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smartwear/app.dart';
import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/core/geo.dart';
import 'package:roj_flutter/core/location.dart';
import 'package:smartwear/state/providers.dart';
import 'package:smartwear/router.dart';
import 'package:roj_flutter/ui/sw_image.dart';

Json _fx(String name) => Map<String, dynamic>.from(jsonDecode(File('test/fixtures/$name.json').readAsStringSync()) as Map);

class _Api extends Api {
  _Api(TokenStore t, {this.nearSaved, this.outOfRange = false}) : super(t, dio: Dio());
  final Json? nearSaved;
  final bool outOfRange;
  final quotes = <Map<String, dynamic>>[];
  final reverses = <Map<String, dynamic>>[];

  @override
  Future<T> get<T>(String path, {Map<String, dynamic>? query}) async {
    final Object body = switch (path) {
      '/config/public' => _fx('config'),
      '/cart' => _fx('cart'),
      '/me/places' => {'saved': <Object>[], 'recent': <Object>[]},
      '/maps/reverse' => () {
        reverses.add(query ?? {});
        final acc = double.tryParse('${query?['accuracy'] ?? ''}');
        return {
          'address': 'Mikocheni B, Kinondoni',
          'area': 'Mikocheni',
          if (acc != null) 'confirm': acc <= 50 ? 'auto' : 'pin',
          if (acc != null) 'nearSaved': nearSaved,
        };
      }(),
      _ => <String, dynamic>{'items': <Object>[]},
    };
    return jsonDecode(jsonEncode(body)) as T;
  }

  @override
  Future<T> post<T>(String path, [Object? body, Map<String, String>? headers]) async {
    if (path == '/checkout/quote') {
      final b = Map<String, dynamic>.from(body as Map? ?? {});
      quotes.add(b);
      final q = _fx('checkout_quote');
      if (outOfRange && b['deliveryOptionId'] != 'pickup') {
        q['options'] = [for (final o in q.list('options')) o.str('kind') == 'pickup' ? o : {...o, 'available': false, 'reason': 'out_of_range'}];
        q['selectedOptionId'] = 'pickup';
        q['problems'] = [
          {'reason': 'out_of_range', 'blocking': true, 'nearestStore': {'name': 'Room Of Jeans · Mbezi Beach', 'radiusMeters': 15000, 'distanceMeters': 21000}, 'pickupAvailable': true},
        ];
        q['canPlace'] = false;
      } else if (b['deliveryOptionId'] != null) {
        q['selectedOptionId'] = b['deliveryOptionId'];
      }
      return jsonDecode(jsonEncode(q)) as T;
    }
    return jsonDecode(jsonEncode(<String, dynamic>{})) as T;
  }
}

/// GPS with a chosen accuracy.
class _Loc extends LocationService {
  _Loc(this.accuracy);
  final double accuracy;
  @override
  Future<LocPermission> permission() async => LocPermission.granted;
  @override
  Stream<LocFix> fixes({double targetAccuracy = 30, Duration timeout = const Duration(seconds: 8)}) async* {
    yield LocFix(const LatLngD(-6.7712, 39.2399), accuracy: accuracy, precise: true);
  }
}

class _SignedIn extends SessionNotifier {
  @override
  SessionState build() => SessionState(user: _fx('me').obj('user') ?? _fx('me'), ready: true);
  @override
  Future<void> restore() async {}
}

Future<_Api> _open(WidgetTester t, {double accuracy = 12, Json? nearSaved, bool outOfRange = false}) async {
  SharedPreferences.setMockInitialValues({'sw.welcomed': true});
  final prefs = await SharedPreferences.getInstance();
  final api = _Api(TokenStore(), nearSaved: nearSaved, outOfRange: outOfRange);
  final container = ProviderContainer(overrides: [
    prefsProvider.overrideWithValue(prefs),
    apiProvider.overrideWithValue(api),
    locationServiceProvider.overrideWithValue(_Loc(accuracy)),
    sessionProvider.overrideWith(_SignedIn.new),
  ]);
  addTearDown(container.dispose);
  await t.binding.setSurfaceSize(const Size(390, 844));
  addTearDown(() => t.binding.setSurfaceSize(null));
  await t.pumpWidget(UncontrolledProviderScope(container: container, child: const SmartWearApp()));
  await t.pump(const Duration(milliseconds: 300));
  container.read(routerProvider).go('/checkout');
  for (var i = 0; i < 12; i++) {
    await t.pump(const Duration(milliseconds: 250));
  }
  return api;
}

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 8; i++) {
    await t.pump(const Duration(milliseconds: 250));
  }
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await t.pump(const Duration(seconds: 1));
}

void main() {
  swImageProvider = (_) => MemoryImage(base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMB/6X6N2cAAAAASUVORK5CYII='));

  group('refine: coarse → precise', () {
    test('stops as soon as a fix is within the target, and never goes back to a worse one', () async {
      final raw = StreamController<LocFix>();
      final out = LocationService.refine(raw.stream, targetAccuracy: 30, timeout: const Duration(seconds: 8)).toList();
      raw
        ..add(const LocFix(LatLngD(0, 0), accuracy: 120))
        ..add(const LocFix(LatLngD(0, 0), accuracy: 200)) // worse: ignored
        ..add(const LocFix(LatLngD(0, 0), accuracy: 60))
        ..add(const LocFix(LatLngD(1, 1), accuracy: 22)) // good enough: done
        ..add(const LocFix(LatLngD(2, 2), accuracy: 5)); // after the end: ignored
      final got = await out.timeout(const Duration(seconds: 2));
      expect(got.map((f) => f.accuracy), [120, 60, 22]);
      expect(got.map((f) => f.precise), [false, false, true]);
      expect(got.last.point, const LatLngD(1, 1));
    });

    test('after the timeout the best fix so far becomes the answer', () async {
      final raw = StreamController<LocFix>();
      final out = LocationService.refine(raw.stream, targetAccuracy: 30, timeout: const Duration(milliseconds: 300)).toList();
      raw
        ..add(const LocFix(LatLngD(0, 0), accuracy: 140))
        ..add(const LocFix(LatLngD(0, 0), accuracy: 75));
      final sw = Stopwatch()..start();
      final got = await out.timeout(const Duration(seconds: 2));
      expect(sw.elapsedMilliseconds, greaterThanOrEqualTo(250));
      expect(got.last.precise, isTrue);
      expect(got.last.accuracy, 75);
      expect(got.where((f) => f.precise), hasLength(1));
    });
  });

  testWidgets('an accurate fix (12 m) confirms the address on its own and names the store', (t) async {
    final api = await _open(t, accuracy: 12);
    expect(api.reverses.any((q) => q['accuracy'] == '12.0'), isTrue, reason: 'the server judges the fix');
    expect(find.text('Confirmed from your location'), findsOneWidget);
    expect(find.text('Edit'), findsOneWidget);
    expect(find.text('Is the pin on your door?'), findsNothing);
    expect(find.text('Delivering from Room Of Jeans · Mlimani City'), findsOneWidget);
    expect(find.textContaining('2.7 km away'), findsOneWidget);
    expect(find.textContaining('arrives in 35–50 min'), findsOneWidget);
    await _close(t);
  });

  testWidgets('a rough fix (120 m) opens the confirm-pin sheet once, with the accuracy', (t) async {
    await _open(t, accuracy: 120);
    expect(find.text('Is the pin on your door?'), findsOneWidget);
    expect(find.textContaining('within 120 m'), findsOneWidget);
    await t.tap(find.text('Confirm this spot'));
    await _settle(t);
    expect(find.text('Is the pin on your door?'), findsNothing);
    expect(find.text('Delivering from Room Of Jeans · Mlimani City'), findsOneWidget);
    await _close(t);
  });

  testWidgets('a saved Home right next to the fix is offered first', (t) async {
    await _open(t, nearSaved: {'id': 'h1', 'kind': 'home', 'label': 'Home', 'address': 'Plot 12, Mikocheni B', 'area': 'Mikocheni B', 'landmarkNote': 'Blue gate', 'location': {'lat': -6.7707, 'lng': 39.2399}, 'distanceMeters': 55});
    final offer = find.text('Use Home · 55 m from here');
    expect(offer, findsOneWidget);
    await t.tap(offer);
    await _settle(t);
    expect(find.text('Mikocheni B'), findsOneWidget);
    expect(offer, findsNothing);
    await _close(t);
  });

  testWidgets('out of range: says which store and offers pickup', (t) async {
    final api = await _open(t, outOfRange: true);
    expect(find.textContaining("You're outside our delivery area. The nearest store, Room Of Jeans · Mbezi Beach, delivers within 15 km."), findsOneWidget);
    final pickup = find.text('Pick up instead');
    expect(pickup, findsOneWidget);
    await t.tap(pickup);
    await _settle(t);
    expect(api.quotes.last['deliveryOptionId'], 'pickup');
    await _close(t);
  });
}
