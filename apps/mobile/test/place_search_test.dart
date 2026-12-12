// Maps §3 — the delivery-address search sheet: 150 ms debounce, stale answers dropped, the server's merged ranking
// rendered by kind (saved → where the rider met you → recent → Google → "Search for …"), Text Search for the query
// row, long-press preview (Place Details prefetched with the session token; the preferred entrance becomes the
// point), pasted points outside Tanzania refused, Google attribution, and "You're near …" chips on the pin screen.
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
import 'package:smartwear/features/checkout/place_picker.dart';
import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/core/geo.dart';
import 'package:roj_flutter/core/location.dart';
import 'package:smartwear/state/providers.dart';
import 'package:smartwear/router.dart';
import 'package:roj_flutter/ui/sw_image.dart';

Json _fx(String name) => Map<String, dynamic>.from(jsonDecode(File('test/fixtures/$name.json').readAsStringSync()) as Map);

const _mlimani = {
  'kind': 'place',
  'placeId': 'ChIJmlimani',
  'primary': 'Mlimani City',
  'secondary': 'Sam Nujoma Rd, Dar es Salaam',
  'matches': [
    {'start': 0, 'end': 4},
  ],
  'distanceMeters': 2100,
  'types': ['shopping_mall'],
};

List<Map<String, Object?>> _ranked(String q) => [
  {
    'kind': 'saved',
    'id': 's1',
    'placeKind': 'home',
    'primary': 'Home',
    'secondary': 'Mikocheni A, house 12',
    'location': {'lat': -6.77, 'lng': 39.24},
    'area': 'Mikocheni',
  },
  {
    'kind': 'handover',
    'id': 's1',
    'placeKind': 'home',
    'primary': 'Home',
    'secondary': 'Mikocheni A, house 12',
    'location': {'lat': -6.7701, 'lng': 39.2402},
  },
  {
    'kind': 'recent',
    'id': 'r1',
    'placeKind': 'recent',
    'primary': 'Rose Garden Rd',
    'secondary': 'Mikocheni B',
    'location': {'lat': -6.76, 'lng': 39.25},
  },
  _mlimani,
  {'kind': 'query', 'primary': q, 'secondary': ''},
];

class _Api extends Api {
  _Api(super.t) : super(dio: Dio());
  final searches = <Map<String, dynamic>>[];
  final textSearches = <Map<String, dynamic>>[];
  final details = <String>[];

  @override
  Future<T> get<T>(String path, {Map<String, dynamic>? query}) async {
    final q = '${query?['q'] ?? ''}';
    if (path == '/maps/search') {
      searches.add(query ?? {});
      if (q.startsWith('slow')) await Future<void>.delayed(const Duration(milliseconds: 600));
    }
    final Object body = switch (path) {
      '/config/public' => _fx('config'),
      '/cart' => _fx('cart'),
      '/me/places' => {'saved': <Object>[], 'recent': <Object>[]},
      '/maps/reverse' => {'address': 'Old Bagamoyo Rd', 'area': 'Mikocheni'},
      '/maps/streetview' => {'available': false},
      '/maps/nearby' => {
        'items': [
          {
            'placeId': 'ChIJshoppers',
            'primary': 'Shoppers Plaza',
            'secondary': 'Old Bagamoyo Rd',
            'location': {'lat': -6.7703, 'lng': 39.2423},
            'distanceMeters': 40,
          },
        ],
        'attribution': 'Google Maps',
      },
      '/maps/search' => switch (q) {
        '51.5, -0.12' => {
          'items': [
            {
              'kind': 'coordinates',
              'primary': '51.500000, -0.120000',
              'secondary': '',
              'location': {'lat': 51.5, 'lng': -0.12},
              'outsideTanzania': true,
            },
          ],
        },
        '-6.77, 39.24' => {
          'items': [
            {
              'kind': 'coordinates',
              'primary': '-6.770000, 39.240000',
              'secondary': '',
              'location': {'lat': -6.77, 'lng': 39.24},
              'outsideTanzania': false,
            },
          ],
        },
        'zzzz' => {
          'items': [
            {'kind': 'query', 'primary': 'zzzz', 'secondary': ''},
          ],
        },
        _ when q.startsWith('slow') => {
          'items': [
            {..._mlimani, 'primary': 'Slow answer'},
          ],
          'attribution': 'Google Maps',
        },
        _ => {'session': query?['session'], 'items': _ranked(q), 'attribution': 'Google Maps'},
      },
      '/maps/textsearch' => () {
        textSearches.add(query ?? {});
        return {
          'items': [
            {
              'kind': 'result',
              'placeId': 'ChIJtotal',
              'primary': 'TotalEnergies Mikocheni',
              'secondary': 'Old Bagamoyo Rd',
              'location': {'lat': -6.7612, 'lng': 39.2468},
              'distanceMeters': 1100,
            },
          ],
          'attribution': 'Google Maps',
        };
      }(),
      _ when path.startsWith('/maps/places/') => () {
        details.add('${path.split('/').last}|${query?['session']}');
        return {
          'placeId': 'ChIJmlimani',
          'name': 'Mlimani City',
          'address': 'Sam Nujoma Rd, Dar es Salaam',
          'lat': -6.7724,
          'lng': 39.2234,
          'area': 'Mlimani',
          'entrances': [
            {'lat': -6.7720, 'lng': 39.2240, 'preferred': true},
          ],
          'photo': {
            'url': 'https://api.test/v1/maps/photo?name=x',
            'attributions': [
              {'name': 'A. Contributor', 'uri': 'https://maps.google.com/contrib/1'},
            ],
          },
          'landmarkHint': 'Across the road from University of Dar es Salaam',
          'attribution': 'Google Maps',
        };
      }(),
      _ => <String, dynamic>{'items': <Object>[]},
    };
    return jsonDecode(jsonEncode(body)) as T;
  }

  @override
  Future<T> post<T>(String path, [Object? body, Map<String, String>? headers]) async {
    if (path == '/checkout/quote') return jsonDecode(jsonEncode(_fx('checkout_quote'))) as T;
    return jsonDecode(jsonEncode(<String, dynamic>{})) as T;
  }
}

class _Loc extends LocationService {
  @override
  Future<LocPermission> permission() async => LocPermission.granted;
  @override
  Future<bool> isApproximate() async => false;
  @override
  Stream<LocFix> fixes({RefinerConfig config = const RefinerConfig()}) async* {
    yield const LocFix(LatLngD(-6.7712, 39.2399), accuracy: 9, precise: true, samples: 3, confidence: FixConfidence.high);
  }
}

class _SignedIn extends SessionNotifier {
  @override
  SessionState build() => SessionState(user: _fx('me').obj('user') ?? _fx('me'), ready: true);
  @override
  Future<void> restore() async {}
}

late ProviderContainer _c;

Future<_Api> _openPicker(WidgetTester t) async {
  SharedPreferences.setMockInitialValues({'sw.welcomed': true});
  final prefs = await SharedPreferences.getInstance();
  final api = _Api(TokenStore());
  _c = ProviderContainer(
    overrides: [
      prefsProvider.overrideWithValue(prefs),
      apiProvider.overrideWithValue(api),
      locationServiceProvider.overrideWithValue(_Loc()),
      sessionProvider.overrideWith(_SignedIn.new),
    ],
  );
  addTearDown(_c.dispose);
  await t.binding.setSurfaceSize(const Size(390, 844));
  addTearDown(() => t.binding.setSurfaceSize(null));
  await t.pumpWidget(UncontrolledProviderScope(container: _c, child: const SmartWearApp()));
  await t.pump(const Duration(milliseconds: 300));
  _c.read(routerProvider).go('/checkout');
  await _settle(t, 12);
  unawaited(showPlacePicker(t.element(find.byType(Scaffold).last)));
  await _settle(t);
  return api;
}

Future<void> _settle(WidgetTester t, [int n = 6]) async {
  for (var i = 0; i < n; i++) {
    await t.pump(const Duration(milliseconds: 250));
  }
}

Future<void> _type(WidgetTester t, String text) async {
  await t.enterText(find.byType(TextField).last, text);
  await _settle(t);
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await t.pump(const Duration(seconds: 1));
}

void main() {
  swImageProvider = (_) => MemoryImage(base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMB/6X6N2cAAAAASUVORK5CYII='));

  testWidgets('typing is debounced by 150 ms and only the last text is searched', (t) async {
    final api = await _openPicker(t);
    final field = find.byType(TextField).last;
    await t.enterText(field, 'Ml');
    await t.pump(const Duration(milliseconds: 80));
    await t.enterText(field, 'Mlim');
    await t.pump(const Duration(milliseconds: 100));
    expect(api.searches, isEmpty);
    await t.pump(const Duration(milliseconds: 60));
    expect(api.searches.map((q) => q['q']), ['Mlim']);
    expect(api.searches.single['lat'], isNotNull, reason: 'biased to the shopper');
    await _close(t);
  });

  testWidgets('the merged list is shown in the server\'s order, with Google attribution', (t) async {
    await _openPicker(t);
    await _type(t, 'mikocheni');
    expect(find.descendant(of: find.byType(ListView).last, matching: find.text('Home')), findsNWidgets(2));
    expect(find.text('Where your rider met you'), findsOneWidget);
    expect(find.text('Rose Garden Rd'), findsOneWidget);
    expect(find.textContaining('Mlimani City', findRichText: true), findsOneWidget);
    expect(find.text('Search for “mikocheni”'), findsOneWidget);
    expect(find.text('Google Maps'), findsOneWidget);
    double y(String s) => t.getTopLeft(find.text(s).first).dy;
    expect(y('Where your rider met you') < y('Rose Garden Rd'), isTrue);
    expect(y('Rose Garden Rd') < y('Search for “mikocheni”'), isTrue);
    await _close(t);
  });

  testWidgets('a slow, out-of-date answer never replaces the newer one', (t) async {
    final api = await _openPicker(t);
    await t.enterText(find.byType(TextField).last, 'slow mall');
    await t.pump(const Duration(milliseconds: 200)); // request in flight (600 ms)
    await _type(t, 'mikocheni');
    await _settle(t, 4);
    expect(api.searches.length, 2);
    expect(find.text('Slow answer'), findsNothing);
    expect(find.text('Search for “mikocheni”'), findsOneWidget);
    await _close(t);
  });

  testWidgets('the query row runs Text Search; a result is set without a details call', (t) async {
    final api = await _openPicker(t);
    await _type(t, 'opposite Total Mikocheni');
    await t.tap(find.text('Search for “opposite Total Mikocheni”'));
    await _settle(t);
    expect(api.textSearches.single['q'], 'opposite Total Mikocheni');
    expect(find.text('RESULTS'), findsOneWidget);
    await t.tap(find.text('TotalEnergies Mikocheni'));
    await _settle(t);
    final p = _c.read(deliveryPointProvider).point!;
    expect((p.point.lat, p.point.lng), (-6.7612, 39.2468));
    expect(p.source, PointSource.search);
    expect(api.details, isEmpty);
    await _close(t);
  });

  testWidgets('long-press previews a place (photo credit, Deliver here) and the preferred entrance is the point', (t) async {
    final api = await _openPicker(t);
    await _type(t, 'Mlimani');
    await t.longPress(find.textContaining('Mlimani City', findRichText: true));
    await _settle(t);
    expect(find.byKey(const ValueKey('place-preview')), findsOneWidget);
    expect(find.text('Photo: A. Contributor'), findsOneWidget);
    expect(api.details.length, 1);
    final session = api.searches.last['session'];
    expect(api.details.single, 'ChIJmlimani|$session', reason: 'same session token: one billed session');
    await t.tap(find.text('Deliver here'));
    await _settle(t);
    expect(api.details.length, 1, reason: 'prefetched details are reused');
    final p = _c.read(deliveryPointProvider).point!;
    expect((p.point.lat, p.point.lng), (-6.7720, 39.2240));
    expect(p.area, 'Mlimani City');
    expect(p.landmark, 'Across the road from University of Dar es Salaam');
    expect(p.placeId, 'ChIJmlimani');
    await _close(t);
  });

  testWidgets('pasted coordinates: inside Tanzania they are used, outside they are refused', (t) async {
    await _openPicker(t);
    await _type(t, '51.5, -0.12');
    expect(find.text('Outside Tanzania — we can\'t deliver there'), findsOneWidget);
    await t.tap(find.textContaining('51.500000'));
    await _settle(t);
    expect(find.byType(TextField), findsWidgets, reason: 'the sheet stays open');
    expect(_c.read(deliveryPointProvider).point?.point.lat, isNot(51.5));
    await _type(t, '-6.77, 39.24');
    await t.tap(find.textContaining('-6.770000'));
    await _settle(t);
    expect(_c.read(deliveryPointProvider).point!.point.lng, 39.24);
    await _close(t);
  });

  testWidgets('no matches says so and still offers the map', (t) async {
    await _openPicker(t);
    await _type(t, 'zzzz');
    expect(find.text('No matches. Try a nearby landmark, or set the pin on the map.'), findsOneWidget);
    expect(find.text('Set on map'), findsOneWidget);
    await _close(t);
  });

  testWidgets('the pin screen suggests nearby landmarks; a tap writes the landmark note', (t) async {
    await _openPicker(t);
    await t.tap(find.text('Set on map'));
    await _settle(t, 10);
    expect(find.byKey(const ValueKey('nearby-chips')), findsOneWidget);
    expect(find.text('You\'re near'), findsOneWidget);
    await t.tap(find.text('Shoppers Plaza'));
    await t.pump();
    expect(find.widgetWithText(TextField, 'Near Shoppers Plaza'), findsOneWidget);
    await _close(t);
  });
}
