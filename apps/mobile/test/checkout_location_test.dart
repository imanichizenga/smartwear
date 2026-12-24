// Maps §2 adds: the fix's confidence goes to the server, approximate-only permission asks for precise, the rider's
// last handover point is offered, the pin sheet pre-fills the landmark from address descriptors and shows Street View,
// and the order carries a location-quality report.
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
import 'package:smartwear/features/checkout/checkout_state.dart';
import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/core/geo.dart';
import 'package:roj_flutter/core/location.dart';
import 'package:roj_flutter/l10n/strings.dart';
import 'package:smartwear/state/providers.dart';
import 'package:smartwear/router.dart';
import 'package:roj_flutter/ui/sw_image.dart';

Json _fx(String name) => Map<String, dynamic>.from(jsonDecode(File('test/fixtures/$name.json').readAsStringSync()) as Map);

class _Api extends Api {
  _Api(TokenStore t, {this.nearSaved, this.outOfRange = false, this.outsideArea = false, this.maintenance = false}) : super(t, dio: Dio());
  final Json? nearSaved;
  final bool outsideArea;
  bool maintenance;
  final notifies = <Map<String, dynamic>>[];
  final streetViews = <Map<String, dynamic>>[];
  final bool outOfRange;
  final quotes = <Map<String, dynamic>>[];
  final reverses = <Map<String, dynamic>>[];

  @override
  Future<T> get<T>(String path, {Map<String, dynamic>? query}) async {
    final Object body = switch (path) {
      '/config/public' => () {
        final c = _fx('config');
        c['features'] = {...?c.obj('features'), 'maintenanceMode': maintenance, 'maintenanceMessage': 'Back at 10:00 with the new collection', 'maintenanceMessageSw': 'Tutarudi saa 4:00'};
        return c;
      }(),
      '/cart' => _fx('cart'),
      '/me/places' => {'saved': <Object>[], 'recent': <Object>[]},
      '/maps/reverse' => () {
        reverses.add(query ?? {});
        final acc = double.tryParse('${query?['accuracy'] ?? ''}');
        return {
          'address': 'Mikocheni B, Kinondoni',
          'area': 'Mikocheni',
          // As the server: approximate / mocked fixes always ask for the pin.
          if (acc != null) 'confirm': acc <= 50 && query?['approximate'] == null && query?['mocked'] == null ? 'auto' : 'pin',
          if (acc != null) 'nearSaved': nearSaved,
          'landmarkHint': 'Across the road from Shoppers Plaza',
        };
      }(),
      '/maps/streetview' => () {
        streetViews.add(query ?? {});
        return {'available': true, 'panoId': 'P1', 'date': '2024-03', 'heading': 41, 'imageUrl': 'https://api.test/v1/maps/streetview/image?pano=P1&t=x'};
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
      if (b['lng'] == 39.2251187) q['store'] = {...?q.obj('store'), 'name': 'Room Of Jeans Sinza'};
      if (outOfRange && b['deliveryOptionId'] != 'pickup') {
        q['options'] = [for (final o in q.list('options')) o.str('kind') == 'pickup' ? o : {...o, 'available': false, 'reason': 'out_of_range'}];
        q['selectedOptionId'] = 'pickup';
        q['problems'] = [
          {'reason': 'out_of_range', 'blocking': true, 'nearestStore': {'name': 'Room Of Jeans · Mbezi Beach', 'radiusMeters': 15000, 'distanceMeters': 21000}, 'pickupAvailable': true},
        ];
        q['canPlace'] = false;
      } else if (outsideArea && b['deliveryOptionId'] != 'pickup') {
        q['problems'] = [
          {'reason': 'outside_service_area', 'blocking': true, 'pickupAvailable': true},
        ];
        q['canPlace'] = false;
      } else if (b['deliveryOptionId'] != null) {
        q['selectedOptionId'] = b['deliveryOptionId'];
      }
      return jsonDecode(jsonEncode(q)) as T;
    }
    if (path == '/launch/notify') notifies.add(Map<String, dynamic>.from(body as Map));
    return jsonDecode(jsonEncode(<String, dynamic>{})) as T;
  }
}

/// GPS with a chosen accuracy.
class _Loc extends LocationService {
  _Loc(this.accuracy, {this.approximate = false});
  final double accuracy;
  bool approximate;
  int preciseAsks = 0;
  @override
  Future<LocPermission> permission() async => LocPermission.granted;
  @override
  Future<bool> isApproximate() async => approximate;
  @override
  Future<bool> requestPrecise() async {
    preciseAsks++;
    approximate = false;
    return true;
  }

  @override
  Stream<LocFix> fixes({RefinerConfig config = const RefinerConfig()}) async* {
    yield LocFix(const LatLngD(-6.7712, 39.2399), accuracy: accuracy, precise: true, samples: 3, confidence: accuracy <= 15 ? FixConfidence.high : accuracy <= 50 ? FixConfidence.medium : FixConfidence.low);
  }
}

class _SignedIn extends SessionNotifier {
  @override
  SessionState build() => SessionState(user: _fx('me').obj('user') ?? _fx('me'), ready: true);
  @override
  Future<void> restore() async {}
}

Future<_Api> _open(WidgetTester t, {double accuracy = 12, Json? nearSaved, bool outOfRange = false, bool outsideArea = false, bool maintenance = false, String locale = 'en', _Loc? loc}) async {
  SharedPreferences.setMockInitialValues({'sw.welcomed': true});
  final prefs = await SharedPreferences.getInstance();
  final api = _Api(TokenStore(), nearSaved: nearSaved, outOfRange: outOfRange, outsideArea: outsideArea, maintenance: maintenance);
  final container = ProviderContainer(overrides: [
    prefsProvider.overrideWithValue(prefs),
    apiProvider.overrideWithValue(api),
    locationServiceProvider.overrideWithValue(loc ?? _Loc(accuracy)),
    sessionProvider.overrideWith(_SignedIn.new),
  ]);
  addTearDown(container.dispose);
  await t.binding.setSurfaceSize(const Size(390, 844));
  addTearDown(() => t.binding.setSurfaceSize(null));
  container.read(localeProvider.notifier).set(locale);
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

  testWidgets('a pin supersedes pending GPS and refreshes the delivering store', (t) async {
    final api = await _open(t);
    final container = ProviderScope.containerOf(t.element(find.byType(SmartWearApp)), listen: false);
    final location = container.read(deliveryPointProvider.notifier);
    final pending = location.locate();
    location.set(const DeliveryPoint(LatLngD(-6.7733875, 39.2251187), label: 'Mori Road', source: PointSource.map));
    await _settle(t);
    await pending;
    expect(api.quotes.last['lng'], 39.2251187);
    expect(find.text('Delivering from Room Of Jeans Sinza'), findsOneWidget);
    expect(find.text('Delivering from Room Of Jeans · Mlimani City'), findsNothing);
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

  testWidgets('the fix\'s confidence goes to the server with it', (t) async {
    final api = await _open(t, accuracy: 9);
    final q = api.reverses.firstWhere((q) => q['accuracy'] != null);
    expect(q['samples'], 3);
    expect(q.containsKey('mocked'), isFalse);
    expect(q.containsKey('approximate'), isFalse);
    await _close(t);
  });

  testWidgets('approximate-only permission: explains, asks for precise, never auto-confirms', (t) async {
    final loc = _Loc(9, approximate: true);
    final api = await _open(t, loc: loc);
    expect(api.reverses.firstWhere((q) => q['accuracy'] != null)['approximate'], 'true');
    expect(find.text('Turn on precise location'), findsOneWidget);
    expect(find.text('Confirmed from your location'), findsNothing);
    expect(find.text('Is the pin on your door?'), findsNothing, reason: 'the precise ask comes first');
    final cta = find.text('Use precise location');
    await t.ensureVisible(cta);
    await t.tap(cta);
    await _settle(t);
    expect(loc.preciseAsks, 1);
    expect(find.text('Turn on precise location'), findsNothing, reason: 'precise now: located again');
    expect(api.reverses.last.containsKey('approximate'), isFalse);
    await t.drag(find.byType(Scrollable).first, const Offset(0, 2000));
    await _settle(t);
    expect(find.text('Confirmed from your location'), findsOneWidget);
    await _close(t);
  });

  testWidgets('a saved place offers where the rider met the shopper last time', (t) async {
    await _open(t, nearSaved: {'id': 'h1', 'kind': 'home', 'label': 'Home', 'address': 'Plot 12, Mikocheni B', 'area': 'Mikocheni B', 'location': {'lat': -6.7707, 'lng': 39.2399}, 'distanceMeters': 55, 'lastHandover': {'location': {'lat': -6.7704, 'lng': 39.2401}, 'metersFromPin': 40}});
    final offer = find.text('Use where the rider met you last time · 40\u00a0m away');
    expect(offer, findsOneWidget);
    await t.tap(offer);
    await _settle(t);
    expect(offer, findsNothing);
    expect(find.text('Mikocheni B'), findsOneWidget);
    await _close(t);
  });

  testWidgets('the pin sheet pre-fills the landmark from descriptors and shows Street View of the street', (t) async {
    final api = await _open(t, accuracy: 120);
    expect(find.text('Is the pin on your door?'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Across the road from Shoppers Plaza'), findsOneWidget);
    expect(api.streetViews, isNotEmpty);
    expect(find.text('Street View near your pin'), findsOneWidget);
    expect(find.text('Google · 2024-03'), findsOneWidget);
    expect(find.text('APPROXIMATE LOCATION'), findsNothing);
    await _close(t);
  });

  test('the order\'s location report: the fix, the confidence and how far the pin moved', () {
    const fix = LocFix(LatLngD(-6.7712, 39.2399), accuracy: 9.4, precise: true, confidence: FixConfidence.high, samples: 4, elapsed: Duration(milliseconds: 3200));
    final moved = DeliveryPointState(permission: LocPermission.granted, point: DeliveryPoint(const LatLngD(-6.7709, 39.2399), source: PointSource.map, landmark: 'Across the road from Shoppers Plaza'), lastFix: fix, landmarkHint: 'Across the road from Shoppers Plaza', confirm: LocConfirm.auto, sawStreetView: true);
    final m = moved.locationMeta();
    expect(m['source'], 'map');
    expect(m['confidence'], 'high');
    expect(m['samples'], 4);
    expect(m['secondsToFix'], 3.2);
    expect((m['pinMovedMeters'] as double).round(), 33);
    expect(m['autoConfirmed'], isFalse);
    expect(m['landmarkFromDescriptor'], isTrue);
    expect(m['streetViewShown'], isTrue);
    final auto = DeliveryPointState(permission: LocPermission.granted, point: DeliveryPoint(fix.point, fix: fix), lastFix: fix, confirm: LocConfirm.auto).locationMeta();
    expect(auto['autoConfirmed'], isTrue);
    expect(auto['pinMovedMeters'], 0);
  });

  testWidgets('approximate-only, and the shopper sets the pin instead', (t) async {
    await _open(t, loc: _Loc(9, approximate: true));
    final pin = find.text('Set the pin myself');
    await t.ensureVisible(pin);
    await t.tap(pin);
    await _settle(t);
    expect(find.text('Is the pin on your door?'), findsOneWidget);
    expect(find.text('APPROXIMATE LOCATION'), findsOneWidget);
    await _close(t);
  });

  // M10 §6 — soft launch.
  testWidgets('outside the launch zones: pickup, change address, or leave your number', (t) async {
    final api = await _open(t, outsideArea: true);
    expect(find.textContaining("We're not in your area yet."), findsOneWidget);
    expect(find.text('Pick up instead'), findsOneWidget);
    await t.ensureVisible(find.byKey(const ValueKey('notify-me')));
    await t.tap(find.byKey(const ValueKey('notify-me')));
    await _settle(t);
    expect(api.notifies.single['lat'], isNotNull);
    expect(find.textContaining("we'll text you when we deliver"), findsWidgets);
    await _close(t);
  });

  testWidgets('maintenance: a calm screen with the admin message; it lifts on "Try again"', (t) async {
    final api = await _open(t, maintenance: true);
    expect(find.byKey(const ValueKey('maintenance-gate')), findsOneWidget);
    expect(find.text("We'll be right back"), findsOneWidget);
    expect(find.text('Back at 10:00 with the new collection'), findsOneWidget);
    expect(find.byKey(const ValueKey('maintenance-orders')), findsOneWidget, reason: 'signed in: tracking stays reachable');
    api.maintenance = false;
    await t.tap(find.byKey(const ValueKey('maintenance-retry')));
    await _settle(t);
    expect(find.byKey(const ValueKey('maintenance-gate')), findsNothing);
    await _close(t);
  });

  testWidgets('maintenance in Swahili uses the Swahili message', (t) async {
    await _open(t, maintenance: true, locale: 'sw');
    expect(find.text('Tutarudi muda si mrefu'), findsOneWidget);
    expect(find.text('Tutarudi saa 4:00'), findsOneWidget);
    await _close(t);
  });

  testWidgets('a 503 maintenance from the server shows the screen before the config catches up', (t) async {
    final api = await _open(t);
    expect(find.byKey(const ValueKey('maintenance-gate')), findsNothing);
    api.onMaintenance?.call('Shopping is paused for a few minutes');
    await t.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('maintenance-gate')), findsOneWidget);
    expect(find.text('Shopping is paused for a few minutes'), findsOneWidget);
    await _close(t);
  });
}
