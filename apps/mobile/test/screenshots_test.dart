// Renders every customer screen from REAL API fixtures (tool/capture_fixtures.py) with the real
// fonts and photos, at iPhone size, light and dark → docs/screenshots/mobile/*.png.
//
// Run (see tool/run_tests.sh): compile with the frontend server, then run with flutter_tester.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart' show TileCoordinates, TileLayer, TileProvider;
import 'package:http/http.dart' as http;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smartwear/app.dart';
import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/core/calls.dart';
import 'package:roj_flutter/ui/call.dart';
import 'package:roj_flutter/core/geo.dart';
import 'package:roj_flutter/core/location.dart';
import 'package:smartwear/state/providers.dart';
import 'package:roj_flutter/l10n/strings.dart';
import 'package:smartwear/router.dart';
import 'package:roj_flutter/ui/sw_image.dart';
import 'package:roj_flutter/ui/sw_map.dart';

final _root = Directory.current.path; // apps/mobile
final _only = (Platform.environment['SHOTS'] ?? '').split(',').where((e) => e.isNotEmpty).toList();

/// The dev-fallback map shots (`sim-*-b-osm-track`) download real OpenStreetMap tiles, so they need the network.
/// They run only with OSM_SHOTS=1: the manual "OSM screenshots" CI workflow, or locally. Otherwise they are
/// reported as skipped (never silently missing).
final _osm = Platform.environment['OSM_SHOTS'] == '1';
final _out = Directory('$_root/../../docs/screenshots/mobile')..createSync(recursive: true);
Json _fx(String name) => Map<String, dynamic>.from(jsonDecode(File('$_root/test/fixtures/$name.json').readAsStringSync()) as Map);
final Map<String, String> _mediaIndex = Map<String, String>.from(jsonDecode(File('$_root/test/fixtures/media_index.json').readAsStringSync()) as Map);

/// Serves captured responses by path — the same JSON the live API returned.
class FixtureApi extends Api {
  FixtureApi(TokenStore t, {this.overrides = const {}}) : super(t, dio: Dio());
  final Map<String, Object Function()> overrides;

  static final _orders = {for (final n in ['track_searching', 'track_on_the_way', 'track_delivered', 'order_detail']) _fx(n)['id']: n};

  @override
  Future<T> get<T>(String path, {Map<String, dynamic>? query}) async {
    final q = query ?? const {};
    final o = overrides[path];
    if (o != null) return o() as T;
    final orderId = RegExp(r'^/me/orders/([0-9a-f-]{36})$').firstMatch(path)?.group(1);
    final Object body = switch (path) {
      _ when orderId != null && _orders[orderId] != null => _fx(_orders[orderId]!),
      '/config/public' => _fx('config'),
      '/home' => _fx('home'),
      '/categories' => _fx('categories'),
      '/looks' => _fx('looks'),
      '/social/posts' => _fx('social_posts'),
      _ when path.startsWith('/social/posts/') => _fx('social_post'),
      '/search/suggest' => _fx('suggest'),
      '/cart' => _fx('cart'),
      '/notifications/unread-count' => {'unread': 2},
      '/me' => _fx('me'),
      '/me/orders' => _fx('orders'),
      '/me/loyalty' => _fx('loyalty'),
      '/me/places' => _fx('places'),
      '/chat/threads/t-1/messages' => _fx('chat_order'),
      // As the server: a fix within 50 m confirms itself, a rougher one asks for the pin.
      '/maps/reverse' => {
        'address': 'Mikocheni B, Kinondoni',
        'area': 'Mikocheni',
        if (q['accuracy'] != null) 'confirm': (double.tryParse('${q['accuracy']}') ?? 999) <= 50 && q['approximate'] == null ? 'auto' : 'pin',
      },
      '/wishlist' => {'boards': <Object>[], 'productIds': [_fx('product_zuri')['id']]},
      '/products' => (q['q'] != null && '${q['q']}'.isNotEmpty) ? _fx('search_dress') : _fx('products_women'),
      '/products/velvet-matte-lipstick' => _fx('product_lipstick'),
      _ when path.startsWith('/products/') => _fx('product_zuri'),
      _ => <String, dynamic>{},
    };
    return body as T;
  }

  @override
  Future<T> post<T>(String path, [Object? body, Map<String, String>? headers]) async {
    final o = overrides['POST $path'];
    if (o != null) return o() as T;
    if (path == '/checkout/quote') return _fx('checkout_quote') as T;
    return <String, dynamic>{} as T;
  }
}

class _FixedLoc extends LocationService {
  _FixedLoc(this.fix, {this.approximate = false});
  final LocFix fix;
  final bool approximate;
  @override
  Future<bool> isApproximate() async => approximate;
  @override
  Stream<LocFix> fixes({RefinerConfig config = const RefinerConfig()}) => Stream.value(fix);
  @override
  Stream<LocFix> track({int distanceFilter = 10, Duration interval = const Duration(seconds: 4), required String notificationTitle, required String notificationText}) => Stream.value(fix);
}

class _SignedIn extends SessionNotifier {
  _SignedIn(this.user);
  final Json? user;
  @override
  SessionState build() => SessionState(user: user, ready: true);
  @override
  Future<void> restore() async {}
}

ImageProvider _fixtureImage(String url) {
  final folder = (Uri.parse(url).path.split('/')..removeLast()).join('/');
  final f = _mediaIndex[folder];
  if (f != null) return FileImage(File('$_root/test/fixtures/media/$f'));
  return MemoryImage(base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMB/6X6N2cAAAAASUVORK5CYII='));
}

Future<void> _loadFonts() async {
  Future<void> family(String name, List<String> files) async {
    final l = FontLoader(name);
    for (final f in files) {
      l.addFont(Future.value(ByteData.view(File('$_root/assets/fonts/$f').readAsBytesSync().buffer)));
    }
    await l.load();
  }

  await family('Fraunces', ['Fraunces-300.ttf', 'Fraunces-400.ttf', 'Fraunces-500.ttf', 'Fraunces-600.ttf', 'Fraunces-300-italic.ttf']);
  await family('Manrope', ['Manrope-400.ttf', 'Manrope-500.ttf', 'Manrope-600.ttf', 'Manrope-700.ttf']);
  await family('Lucide300', ['Lucide300.ttf']);
  // A few controls use Material's outline icons (the chat's emoji toggle); the app bundles the font, tests don't.
  final sdk = Platform.environment['FLUTTER_ROOT'] ?? '${Platform.environment['HOME']}/sdks/flutter';
  final material = File('$sdk/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
  if (material.existsSync()) await (FontLoader('MaterialIcons')..addFont(Future.value(ByteData.view(material.readAsBytesSync().buffer)))).load();
}

/// OSM tiles for the dev-fallback shots. Network images don't resolve inside the widget-test zone, so a first
/// render pass records the tiles the map wants, they're fetched for real (runAsync) into a local cache, and a
/// second pass paints them from disk. Cached across runs, so repeat runs don't touch the OSM servers.
class _DiskTileProvider extends TileProvider {
  _DiskTileProvider(this.dir);
  final Directory dir;
  final wanted = <String>{};
  static final _clear = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMB/6X6N2cAAAAASUVORK5CYII=');

  File _file(TileCoordinates c) => File('${dir.path}/${c.z}_${c.x}_${c.y}.png');

  @override
  ImageProvider getImage(TileCoordinates c, TileLayer options) {
    final f = _file(c);
    if (f.existsSync()) return FileImage(f);
    wanted.add('${c.z}/${c.x}/${c.y}');
    return MemoryImage(_clear);
  }

  /// Returns true when new tiles were downloaded (a second render pass is needed).
  Future<bool> fetchWanted() async {
    final todo = wanted.toList();
    wanted.clear();
    for (final k in todo) {
      final f = File('${dir.path}/${k.replaceAll('/', '_')}.png');
      if (f.existsSync()) continue;
      final r = await http.get(Uri.parse('https://tile.openstreetmap.org/$k.png'), headers: {'User-Agent': 'flutter_map (africa.smartwear.app; dev screenshots)'});
      if (r.statusCode == 200) f.writeAsBytesSync(r.bodyBytes);
    }
    return todo.isNotEmpty;
  }
}

final _diskTiles = _DiskTileProvider(Directory('${Directory.systemTemp.path}/sw-osm-tiles')..createSync(recursive: true));

class Shot {
  const Shot(this.name, this.path, {this.signedIn = true, this.height = 844, this.width = 390, this.textScale = 1, this.prefs = const {}, this.scroll = 0, this.locale = 'en', this.after, this.overrides = const {}, this.rounds = 8, this.fix, this.mapsProvider, this.approximate = false});
  final LocFix? fix;

  /// Location permission is "approximate" only (Maps §2 precise-location ask).
  final bool approximate;

  /// maps.google.provider in /config/public; "simulation" + [devTilesForTest] renders the OSM tile fallback
  /// with real tiles (network enabled for that shot only).
  final String? mapsProvider;
  final double width, textScale;
  final Map<String, Object> prefs;
  final Map<String, Object Function()> overrides;
  final int rounds;
  final String name, path;
  final bool signedIn;
  final double height;
  final double scroll;
  final String locale;
  final Future<void> Function(WidgetTester t)? after;
}

Json _trackWithTraffic() {
  final o = _fx('track_on_the_way');
  return {...o, 'delivery': {...o['delivery'] as Map<String, dynamic>, 'route': "brih@gfmnFHs@Fs@Ds@Ds@Bs@Du@Ds@Fs@Fs@Hs@Js@Hs@Ju@Hs@Fs@Ds@@s@?s@Es@Gq@Is@Ms@Oq@Oq@Qs@Oq@Os@Mq@Ks@Ks@Kq@Is@Kq@Ks@Mq@Ms@", 'routeTraffic': [{'from': 0, 'to': 9, 'speed': 'NORMAL'}, {'from': 9, 'to': 18, 'speed': 'SLOW'}, {'from': 18, 'to': 26, 'speed': 'TRAFFIC_JAM'}, {'from': 26, 'to': 36, 'speed': 'NORMAL'}]}};
}

const _nearestRoad = {'suggest': true, 'location': {'lat': -6.77065, 'lng': 39.2402}, 'distanceMeters': 48};

final _inboxWithMap = {
  'unread': 1,
  'items': [
    {'id': 'n1', 'type': 'order', 'title': 'Your order is on the way', 'body': 'Juma is bringing order RJ-2322-28. About 7 min.', 'data': {'orderId': '8d8c66a8-36c1-4e04-af56-0939f5a07585', 'status': 'ON_THE_WAY', 'mapImage': 'https://api.test/v1/maps/static?s=x&exp=1&t=x', 'mapImageDark': 'https://api.test/v1/maps/dark/static?s=x&exp=1&t=x'}, 'image': null, 'readAt': null, 'createdAt': DateTime.now().subtract(const Duration(minutes: 2)).toUtc().toIso8601String()},
    {'id': 'n2', 'type': 'order', 'title': 'Order confirmed', 'body': 'Your order RJ-2322-28 is confirmed. We are preparing it now.', 'data': {'orderId': '8d8c66a8-36c1-4e04-af56-0939f5a07585', 'status': 'CONFIRMED'}, 'image': null, 'readAt': DateTime.now().toUtc().toIso8601String(), 'createdAt': DateTime.now().subtract(const Duration(minutes: 24)).toUtc().toIso8601String()},
  ],
};

const _roughFix = LocFix(LatLngD(-6.7712, 39.2399), accuracy: 120, precise: true, samples: 1);
final _streetView = {'available': true, 'panoId': 'P1', 'date': '2024-03', 'heading': 41, 'imageUrl': 'https://api.test/v1/maps/streetview/image?pano=P1&t=x'};
final _homeWithHandover = {
  'id': 'h1', 'kind': 'home', 'label': 'Home', 'address': 'Plot 12, Mikocheni B', 'area': 'Mikocheni B', 'landmarkNote': 'Blue gate',
  'location': {'lat': -6.7707, 'lng': 39.2399}, 'distanceMeters': 55,
  'lastHandover': {'location': {'lat': -6.7704, 'lng': 39.2401}, 'metersFromPin': 40},
};
Json _reverseWith({String? hint, String confirm = 'pin', Json? nearSaved}) =>
    {'address': 'Mikocheni B, Kinondoni', 'area': 'Mikocheni', 'confirm': confirm, 'landmarkHint': ?hint, 'nearSaved': ?nearSaved};

final _pendingTerms = {
  'pending': [
    {'key': 'termsOfService', 'slug': 'terms', 'title': 'Terms of Service', 'version': 2, 'reason': 'updated', 'url': 'https://roomofjeans.co.tz/legal/terms'},
    {'key': 'privacyPolicy', 'slug': 'privacy', 'title': 'Privacy Policy', 'version': 2, 'reason': 'updated', 'url': 'https://roomofjeans.co.tz/legal/privacy'},
  ],
};

final shots = <Shot>[
  const Shot('01-welcome', '/welcome', signedIn: false),
  const Shot('02-phone', '/auth/phone', signedIn: false),
  const Shot('03-otp', '/auth/otp?phone=%2B255712345678', signedIn: false),
  const Shot('04-style-quiz', '/auth/quiz'),
  const Shot('10-home', '/'),
  const Shot('11-home-full', '/', height: 4200),
  const Shot('12-home-sw', '/', locale: 'sw'),
  const Shot('13-category-drawer', '/', after: _openWomen),
  const Shot('14-home-small', '/', width: 360, height: 780, textScale: 1.3),
  const Shot('15-category-drawer-small', '/', width: 360, height: 780, textScale: 1.3, after: _openWomen),
  const Shot('16-home-posts', '/', height: 1700),
  // Header categories menu: Home closed, menu open, drawer — 390 / 360 wide, text 1.0 / 1.3 (before = chips row).
  for (final w in [390.0, 360.0])
    for (final ts in [1.0, 1.3]) ...[
      Shot('hm-${w.round()}-${(ts * 10).round()}-1-home', '/', width: w, height: w == 390 ? 844 : 780, textScale: ts, prefs: _hintSeen),
      Shot('hm-${w.round()}-${(ts * 10).round()}-2-menu', '/', width: w, height: w == 390 ? 844 : 780, textScale: ts, prefs: _hintSeen, after: _openMenu),
      Shot('hm-${w.round()}-${(ts * 10).round()}-3-drawer', '/', width: w, height: w == 390 ? 844 : 780, textScale: ts, prefs: _hintSeen, after: _openWomen),
    ],
  const Shot('hm-390-10-4-hint', '/'),
  // Room of Jeans fixes (hero carousel, labelled header buttons, bag without the promo field) — 390 / 360, text 1.0 / 1.3.
  for (final w in [390.0, 360.0])
    for (final ts in [1.0, 1.3]) ...[
      Shot('rj-${w.round()}-${(ts * 10).round()}-1-home', '/', width: w, height: w == 390 ? 844 : 780, textScale: ts, prefs: _hintSeen),
      Shot('rj-${w.round()}-${(ts * 10).round()}-2-menu', '/', width: w, height: w == 390 ? 844 : 780, textScale: ts, prefs: _hintSeen, after: _openMenu),
      Shot('rj-${w.round()}-${(ts * 10).round()}-3-bag', '/bag', width: w, height: w == 390 ? 844 : 780, textScale: ts),
    ],
  const Shot('rj-390-10-4-sw-home', '/', locale: 'sw', prefs: _hintSeen),
  Shot('rj-390-10-5-bag-promo', '/bag', overrides: {'/cart': () => {..._fx('cart'), 'promo': {'code': 'WELCOME10', 'ok': true, 'discount': 5000, 'freeDelivery': false}, 'discount': 5000, 'total': (_fx('cart')['total'] as int) - 5000}}),
  const Shot('17-story-instagram', '/', after: _openIgStory),
  const Shot('18-post-viewer', '/post/33333333-3333-4333-8333-333333333330', height: 1500),
  const Shot('19-posts-grid', '/posts'),
  const Shot('20-discover', '/discover'),
  const Shot('30-search', '/search', prefs: _recent),
  const Shot('31-search-typing', '/search', after: _typeDre),
  const Shot('32-search-results', '/search', after: _submitDress),
  const Shot('33-search-results-small', '/search', width: 360, height: 780, textScale: 1.3, after: _submitDress),
  const Shot('34-search-results-grid', '/search', prefs: {'sw.searchView': 'grid'}, after: _submitDress),
  const Shot('35-search-small', '/search', width: 360, height: 780, textScale: 1.3, prefs: _recent),
  const Shot('40-category-women', '/c/women?title=Women'),
  // M7 — in-app calls (customer side): the rider ringing, a live call (muted), a failed call offering the phone call,
  // and the "Call in app / Phone call" choice. 390 / 360, text 1.0 / 1.3.
  for (final w in const [360.0, 390.0])
    for (final ts in const [1.0, 1.3]) ...[
      Shot('ca-${w.round()}-${(ts * 10).round()}-1-incoming', '/orders', width: w, height: w == 390 ? 844 : 780, textScale: ts, after: _callIncoming),
      Shot('ca-${w.round()}-${(ts * 10).round()}-2-active', '/orders', width: w, height: w == 390 ? 844 : 780, textScale: ts, after: _callActive),
    ],
  const Shot('ca-390-10-3-failed', '/orders', after: _callFailed),
  const Shot('ca-390-10-4-staff', '/orders', after: _callStaff),
  const Shot('ca-390-10-5-incoming-sw', '/orders', locale: 'sw', after: _callIncoming),
  Shot('ca-390-10-6-options', '/orders', overrides: {'/config/public': () => {..._fx('config'), 'calls': {'provider': 'livekit', 'ringTimeoutSeconds': 30}}}, after: _callOptions),
  // M6 — the order's 3-party chat (customer view): role labels, trip events, a pin, quick replies.
  for (final w in const [360.0, 390.0])
    for (final ts in const [1.0, 1.3]) Shot('ch-${w.round()}-${(ts * 10).round()}-order-chat', '/chat/t-1?title=Juma', width: w, height: w == 390 ? 844 : 780, textScale: ts),
  Shot('ch-390-10-order-chat-closed', '/chat/t-1?title=Juma', overrides: {'/chat/threads/t-1/messages': () => {..._fx('chat_order'), 'thread': {...(_fx('chat_order')['thread'] as Map), 'canReply': false, 'window': {'open': false}}}}),
  const Shot('ch-390-10-order-chat-sw', '/chat/t-1?title=Juma', locale: 'sw'),
  const Shot('50-product', '/p/zuri-linen-maxi-dress'),
  const Shot('51-product-full', '/p/zuri-linen-maxi-dress', height: 2600),
  const Shot('52-product-beauty', '/p/velvet-matte-lipstick', height: 1900),
  const Shot('60-bag', '/bag'),
  const Shot('70-profile', '/profile', height: 1300),
  const Shot('71-profile-guest', '/profile', signedIn: false),
  // M10 §2: a new Terms version was published since this customer accepted → the calm sheet on the next open.
  Shot('72-terms-updated', '/profile', rounds: 14, overrides: {'/me/legal': () => _pendingTerms}),
  Shot('73-terms-updated-sw', '/profile', locale: 'sw', rounds: 14, overrides: {'/me/legal': () => _pendingTerms}),
  const Shot('80-checkout', '/checkout'),
  const Shot('81-checkout-full', '/checkout', height: 1500),
  const Shot('82-place-search', '/checkout', after: _openPlaces),
  // M2 — the location confirms itself when accurate (store named with distance + ETA); a rough fix asks for the pin.
  for (final w in [390.0, 360.0])
    for (final ts in [1.0, 1.3]) ...[
      Shot('m2-${w.round()}-${(ts * 10).round()}-1-auto', '/checkout', width: w, height: w == 390 ? 844 : 780, textScale: ts),
      Shot('m2-${w.round()}-${(ts * 10).round()}-2-pin', '/checkout', width: w, height: w == 390 ? 844 : 780, textScale: ts, fix: const LocFix(LatLngD(-6.7712, 39.2399), accuracy: 120, precise: true)),
    ],
  Shot('m2-390-10-3-out-of-range', '/checkout', height: 1100, overrides: {'POST /checkout/quote': _outOfRange}),
  const Shot('m2-390-10-4-sw-auto', '/checkout', locale: 'sw'),
  // Maps §2: the pin sheet with a landmark hint (address descriptors) and Street View of the street; the
  // precise-location ask; the rider's last handover point offered with a saved place.
  Shot('maps2-390-10-1-pin-hints', '/checkout', fix: _roughFix, overrides: {'/maps/reverse': () => _reverseWith(hint: 'Across the road from Shoppers Plaza'), '/maps/streetview': () => _streetView}),
  Shot('maps2-390-10-2-pin-hints-sw', '/checkout', locale: 'sw', fix: _roughFix, overrides: {'/maps/reverse': () => _reverseWith(hint: "Ng'ambo ya barabara kutoka Shoppers Plaza"), '/maps/streetview': () => _streetView}),
  const Shot('maps2-390-10-3-precise-ask', '/checkout', approximate: true),
  Shot('maps2-390-10-4-handover', '/checkout', overrides: {'/maps/reverse': () => _reverseWith(confirm: 'auto', nearSaved: _homeWithHandover)}),
  // Maps §3: the merged search (saved → where the rider met you → recent → Google → "Search for …"), a long-press
  // preview with the place's photo, Text Search results for a landmark phrase, and "You're near …" on the pin sheet.
  Shot('maps3-390-10-1-search', '/checkout', overrides: _searchApi, after: (t) => _typePlace(t, 'mikocheni')),
  Shot('maps3-390-10-2-search-sw', '/checkout', locale: 'sw', overrides: _searchApi, after: (t) => _typePlace(t, 'mikocheni')),
  Shot('maps3-390-10-3-preview', '/checkout', overrides: _searchApi, after: _previewPlace),
  Shot('maps3-390-10-4-textsearch', '/checkout', overrides: _searchApi, after: _textSearchPlace),
  Shot('maps3-390-10-5-pin-nearby', '/checkout', fix: _roughFix, overrides: {..._searchApi, '/maps/reverse': () => _reverseWith(hint: 'Across the road from Shoppers Plaza')}),
  Shot('maps3-360-13-6-search-small', '/checkout', width: 360, height: 780, textScale: 1.3, overrides: _searchApi, after: (t) => _typePlace(t, 'mikocheni')),
  const Shot('85-orders', '/orders'),
  // Maps §4: traffic on the rider's route (amber slow, red jam), and the nearest-road hint on a pin inside a block.
  Shot('maps4-390-10-1-track-traffic', '/orders/8d8c66a8-36c1-4e04-af56-0939f5a07585/track', overrides: {'/me/orders/8d8c66a8-36c1-4e04-af56-0939f5a07585': _trackWithTraffic}, rounds: 12),
  Shot('maps4-390-10-2-track-traffic-sw', '/orders/8d8c66a8-36c1-4e04-af56-0939f5a07585/track', locale: 'sw', overrides: {'/me/orders/8d8c66a8-36c1-4e04-af56-0939f5a07585': _trackWithTraffic}, rounds: 12),
  Shot('maps4-390-10-3-nearest-road', '/checkout', fix: _roughFix, overrides: {..._searchApi, '/maps/nearest-road': () => _nearestRoad}),
  Shot('maps4-390-10-4-nearest-road-sw', '/checkout', locale: 'sw', fix: _roughFix, overrides: {..._searchApi, '/maps/nearest-road': () => _nearestRoad}),
  // Maps §6: delivery notifications carry a branded static map.
  Shot('maps6-390-10-1-notification-map', '/notifications', overrides: {'/me/notifications': () => _inboxWithMap}),
  Shot('maps6-390-10-2-notification-map-sw', '/notifications', locale: 'sw', overrides: {'/me/notifications': () => _inboxWithMap}),
  // M10 §6: maintenance — a calm screen with the admin's message, both languages.
  Shot('m10-6-390-1-maintenance', '/', overrides: {'/config/public': () => _maintenanceConfig}),
  Shot('m10-6-390-2-maintenance-sw', '/', locale: 'sw', overrides: {'/config/public': () => _maintenanceConfig}),
  const Shot('90-track-searching', '/orders/0ba88df8-8e15-4efc-8dab-2004964a992c/track'),
  const Shot('91-track-on-the-way', '/orders/8d8c66a8-36c1-4e04-af56-0939f5a07585/track'),
  const Shot('92-track-delivered', '/orders/a0900983-b389-4416-87ea-7aedc07199c1/track'),
  // M4 — Rider Mode moved to the Rider app; /rider is now the install page.
  const Shot('95-get-rider-app', '/rider'),
  // Milestone 1 — maps simulation: before = plan view (no key), after = OSM tiles in debug builds. 390/360 × 1.0/1.3.
  for (final w in [390.0, 360.0])
    for (final ts in [1.0, 1.3])
      for (final prov in ['google', 'simulation']) ...[
        Shot('sim-${w.round()}-${(ts * 10).round()}-${prov == 'google' ? 'a-plan' : 'b-osm'}-track', '/orders/8d8c66a8-36c1-4e04-af56-0939f5a07585/track', width: w, height: w == 390 ? 844 : 780, textScale: ts, mapsProvider: prov, rounds: 14),
      ],
];

Json get _maintenanceConfig {
  final c = _fx('config');
  c['features'] = {...?c.obj('features'), 'maintenanceMode': true, 'maintenanceMessage': "We're restocking for the new collection. Back at 10:00.", 'maintenanceMessageSw': 'Tunaongeza bidhaa za mkusanyiko mpya. Tutarudi saa 4:00.'};
  return c;
}

const _hintSeen = {'sw.categoriesHintSeen': true, 'sw.heroPeeked': true};

/// The hanger opens the menu (after); before the change there is no hanger and nothing happens.
Future<void> _openMenu(WidgetTester t) async {
  final hanger = find.bySemanticsLabel('Categories');
  if (hanger.evaluate().isEmpty) return;
  await t.tap(hanger.first, warnIfMissed: false);
  await _settle(t, rounds: 4);
}

const _recent = {'sw.recentSearches': ['linen dress', 'gold hoops', 'kanga skirt']};

Future<void> _openWomen(WidgetTester t) async {
  await _openMenu(t);
  await t.tap(find.text('Women').first, warnIfMissed: false);
  await _settle(t, rounds: 6);
}

Future<void> _openIgStory(WidgetTester t) async {
  await t.tap(find.bySemanticsLabel(RegExp('Story from @roomofjeans')).first, warnIfMissed: false);
  await _settle(t, rounds: 4);
}

CallController _calls(WidgetTester t) => ProviderScope.containerOf(t.element(find.byType(CallHost))).read(callControllerProvider.notifier);

Future<void> _callIncoming(WidgetTester t) async {
  _calls(t).debugShow(const CallState(phase: CallPhase.incoming, id: 'c-1', orderNumber: 'RJ-1042', otherRole: 'rider', otherName: 'Juma'));
  await _settle(t, rounds: 4);
}

Future<void> _callActive(WidgetTester t) async {
  _calls(t).debugShow(CallState(phase: CallPhase.active, id: 'c-1', orderNumber: 'RJ-1042', otherRole: 'rider', otherName: 'Juma', phone: '+255712000111', muted: true, acceptedAt: DateTime.now().subtract(const Duration(seconds: 83))));
  await _settle(t, rounds: 4);
}

Future<void> _callFailed(WidgetTester t) async {
  _calls(t).debugShow(const CallState(phase: CallPhase.ended, id: 'c-1', orderNumber: 'RJ-1042', otherRole: 'rider', otherName: 'Juma', phone: '+255712000111', outcome: 'failed'));
  await _settle(t, rounds: 4);
}

Future<void> _callStaff(WidgetTester t) async {
  _calls(t).debugShow(const CallState(phase: CallPhase.outgoing, id: 'c-1', orderNumber: 'RJ-1042', otherRole: 'staff', otherName: 'Amina · Room Of Jeans', ringing: true));
  await _settle(t, rounds: 4);
}

Future<void> _callOptions(WidgetTester t) async {
  final ref = t.element(find.byType(CallHost)) as WidgetRef;
  final ctx = t.state<NavigatorState>(find.byType(Navigator).first).context;
  showCallOptions(ctx, ref, orderId: 'o-1', to: 'rider', name: 'Juma', phone: '+255712000111').ignore();
  await _settle(t, rounds: 4);
}

Future<void> _typeDre(WidgetTester t) async {
  await t.enterText(find.byType(TextField).first, 'dre');
  await _settle(t, rounds: 4);
}

Future<void> _submitDress(WidgetTester t) async {
  await t.enterText(find.byType(TextField).first, 'dress');
  await t.testTextInput.receiveAction(TextInputAction.search);
  await _settle(t, rounds: 4);
}

Json _outOfRange() {
  final q = _fx('checkout_quote');
  q['options'] = [for (final o in q.list('options')) o.str('kind') == 'pickup' ? o : {...o, 'available': false, 'reason': 'out_of_range'}];
  q['selectedOptionId'] = null;
  q['store'] = null;
  q['problems'] = [
    {'reason': 'out_of_range', 'blocking': true, 'nearestStore': {'name': 'Room Of Jeans · Mbezi Beach', 'radiusMeters': 15000, 'distanceMeters': 21000}, 'pickupAvailable': true},
  ];
  q['canPlace'] = false;
  return q;
}

final Map<String, Object Function()> _searchApi = {
  '/maps/search': () => {
        'session': 's',
        'attribution': 'Google Maps',
        'items': [
          {'kind': 'saved', 'id': 's1', 'placeKind': 'home', 'primary': 'Home', 'secondary': 'Mikocheni A, Plot 12, blue gate', 'location': {'lat': -6.7700, 'lng': 39.2400}, 'area': 'Mikocheni'},
          {'kind': 'handover', 'id': 's1', 'placeKind': 'home', 'primary': 'Home', 'secondary': 'Mikocheni A, Plot 12, blue gate', 'location': {'lat': -6.7701, 'lng': 39.2402}},
          {'kind': 'recent', 'id': 'r1', 'placeKind': 'recent', 'primary': 'Rose Garden Rd', 'secondary': 'Mikocheni B', 'location': {'lat': -6.7600, 'lng': 39.2500}},
          {'kind': 'place', 'placeId': 'ChIJmikocheniB', 'primary': 'Mikocheni B', 'secondary': 'Kinondoni, Dar es Salaam', 'matches': [{'start': 0, 'end': 9}], 'distanceMeters': 900},
          {'kind': 'place', 'placeId': 'ChIJmlimani', 'primary': 'Mlimani City', 'secondary': 'Sam Nujoma Rd, Dar es Salaam', 'matches': <Object>[], 'distanceMeters': 3400},
          {'kind': 'query', 'primary': 'mikocheni', 'secondary': ''},
        ],
      },
  '/maps/textsearch': () => {
        'attribution': 'Google Maps',
        'items': [
          {'kind': 'result', 'placeId': 'ChIJtotal', 'primary': 'TotalEnergies Mikocheni', 'secondary': 'Old Bagamoyo Rd, Dar es Salaam', 'location': {'lat': -6.7612, 'lng': 39.2468}, 'distanceMeters': 1100},
          {'kind': 'result', 'placeId': 'ChIJshoppers', 'primary': 'Shoppers Plaza', 'secondary': 'Old Bagamoyo Rd, Mikocheni', 'location': {'lat': -6.7703, 'lng': 39.2423}, 'distanceMeters': 1400},
        ],
      },
  '/maps/places/ChIJmlimani': () => {
        'placeId': 'ChIJmlimani', 'name': 'Mlimani City', 'address': 'Sam Nujoma Rd, Mlimani, Dar es Salaam', 'lat': -6.7724, 'lng': 39.2234, 'area': 'Mlimani',
        'entrances': [{'lat': -6.7720, 'lng': 39.2240, 'preferred': true}],
        'photo': {'url': 'https://api.test/v1/maps/photo?name=x', 'attributions': [{'name': 'A. Contributor'}]},
      },
  '/maps/nearby': () => {
        'attribution': 'Google Maps',
        'items': [
          {'placeId': 'ChIJshoppers', 'primary': 'Shoppers Plaza', 'location': {'lat': -6.7703, 'lng': 39.2423}, 'distanceMeters': 40},
          {'placeId': 'ChIJtotal', 'primary': 'TotalEnergies', 'location': {'lat': -6.7708, 'lng': 39.2410}, 'distanceMeters': 95},
        ],
      },
};

Future<void> _typePlace(WidgetTester t, String text) async {
  await _openPlaces(t);
  await _settle(t);
  await t.enterText(find.byType(TextField).last, text);
  await _settle(t);
}

Future<void> _previewPlace(WidgetTester t) async {
  await _typePlace(t, 'mlimani');
  await t.longPress(find.descendant(of: find.byType(ListView).last, matching: find.textContaining('Mlimani City', findRichText: true)).first, warnIfMissed: false);
  await _settle(t);
}

Future<void> _textSearchPlace(WidgetTester t) async {
  await _typePlace(t, 'opposite Total Mikocheni');
  final row = find.byKey(const ValueKey('query-row'));
  if (row.evaluate().isNotEmpty) await t.tap(row, warnIfMissed: false);
  await _settle(t);
}

Future<void> _openPlaces(WidgetTester t) async {
  final f = find.bySemanticsLabel(RegExp('Deliver to|Change delivery|Peleka', caseSensitive: false));
  if (f.evaluate().isNotEmpty) await t.tap(f.first, warnIfMissed: false);
}

Future<void> _settle(WidgetTester t, {int rounds = 8}) async {
  for (var i = 0; i < rounds; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
    await t.pump(const Duration(milliseconds: 120));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  swImageProvider = _fixtureImage;

  setUpAll(_loadFonts);

  for (final theme in [ThemeMode.light, ThemeMode.dark]) {
    for (final s in shots.where((s) => _only.isEmpty || _only.any(s.name.startsWith))) {
      testWidgets('${s.name} ${theme.name}', (t) async {
        t.view.physicalSize = Size(s.width * 3, s.height * 3);
        t.platformDispatcher.textScaleFactorTestValue = s.textScale;
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        t.view.devicePixelRatio = 3;
        t.view.padding = const FakeViewPadding(top: 47 * 3, bottom: 34 * 3);
        t.view.viewPadding = const FakeViewPadding(top: 47 * 3, bottom: 34 * 3);
        addTearDown(t.view.reset);
        devTilesForTest = s.mapsProvider == 'simulation';
        tileProviderForTest = devTilesForTest ? _diskTiles : null;
        if (devTilesForTest) HttpOverrides.global = null; // real OSM tiles for the dev-fallback shots
        addTearDown(() => devTilesForTest = false);
        final overrides = {
          if (s.mapsProvider != null) '/config/public': () => {..._fx('config'), 'maps_google': {...?_fx('config').obj('maps_google'), 'provider': s.mapsProvider}},
          ...s.overrides,
        };
        SharedPreferences.setMockInitialValues({'sw.theme': theme.name, 'sw.welcomed': true, ...s.prefs});
        final prefs = await SharedPreferences.getInstance();
        final tokens = TokenStore();
        final me = _fx('me');
        final key = GlobalKey();
        final container = ProviderContainer(overrides: [
          prefsProvider.overrideWithValue(prefs),
          apiProvider.overrideWithValue(FixtureApi(tokens, overrides: overrides)),
          if (s.fix != null || s.approximate) locationServiceProvider.overrideWithValue(_FixedLoc(s.fix ?? LocationService.testFix, approximate: s.approximate)),
          sessionProvider.overrideWith(() => _SignedIn(s.signedIn ? (me.obj('user') ?? me) : null)),
        ]);
        container.read(localeProvider.notifier).set(s.locale);
        Future<void> render() async {
          await t.pumpWidget(UncontrolledProviderScope(container: container, child: RepaintBoundary(key: key, child: const SmartWearApp())));
          await t.pump();
          container.read(routerProvider).go(s.path);
          await _settle(t, rounds: s.rounds);
          await s.after?.call(t);
          await _settle(t, rounds: 6);
        }

        await render();
        if (devTilesForTest && (await t.runAsync(_diskTiles.fetchWanted) ?? false)) {
          await t.pumpWidget(const SizedBox());
          await t.pump(const Duration(seconds: 1));
          await render();
        }
        final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(key));
        await t.runAsync(() async {
          final ui.Image img = await boundary.toImage(pixelRatio: 2);
          final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
          File('${_out.path}/${s.name}-${theme.name}.png').writeAsBytesSync(bytes!.buffer.asUint8List());
        });
        // Tear the tree down so repeating animations and timers stop before the test ends.
        await t.pumpWidget(const SizedBox());
        container.dispose();
        await t.pump(const Duration(seconds: 1));
      }, skip: s.mapsProvider == 'simulation' && !_osm ? true : null);
    }
  }
}
