// Bag without the promo code box (checkout.promoCodeEntry, default "hidden"); applied promos still show; a promo
// link applies its code; "bag" and "checkout" modes put the box where they say.
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smartwear/app.dart';
import 'package:roj_flutter/core/api.dart';
import 'package:smartwear/state/providers.dart';
import 'package:smartwear/router.dart';
import 'package:roj_flutter/ui/sw_image.dart';

/// Fails on main since before M4 (see docs/DECISIONS.md, "Known-failing customer tests"); CI runs it non-blocking.
Json _fx(String name) => Map<String, dynamic>.from(jsonDecode(File('test/fixtures/$name.json').readAsStringSync()) as Map);

const _promo = {'code': 'WELCOME10', 'ok': true, 'discount': 5000, 'freeDelivery': false};

class _Api extends Api {
  _Api(TokenStore t, {this.entry, this.applied = false}) : super(t, dio: Dio());
  final String? entry;
  bool applied;
  final posts = <String, Object?>{};

  Json _cart() => applied ? {..._fx('cart'), 'promo': _promo, 'discount': 5000} : _fx('cart');

  @override
  Future<T> get<T>(String path, {Map<String, dynamic>? query}) async {
    final Object body = switch (path) {
      '/config/public' => {
          ..._fx('config'),
          'checkout': {...?_fx('config').obj('checkout'), 'locationMode': 'manual', 'promoCodeEntry': ?entry},
        },
      '/cart' => _cart(),
      '/home' => {'sections': <Object>[]},
      '/me/places' => {'items': <Object>[]},
      '/wishlist' => {'boards': <Object>[], 'productIds': <Object>[]},
      _ => <String, dynamic>{'items': <Object>[]},
    };
    return jsonDecode(jsonEncode(body)) as T;
  }

  @override
  Future<T> post<T>(String path, [Object? body, Map<String, String>? headers]) async {
    posts[path] = body;
    if (path == '/cart/promo') {
      applied = true;
      return jsonDecode(jsonEncode(_cart())) as T;
    }
    if (path == '/checkout/quote') {
      final q = _fx('checkout_quote');
      return jsonDecode(jsonEncode({...q, 'cart': {...?q.obj('cart'), if (applied) 'promo': _promo, if (applied) 'discount': 5000}})) as T;
    }
    return <String, dynamic>{} as T;
  }

  @override
  Future<T> delete<T>(String path, {Object? body}) async {
    if (path == '/cart/promo') applied = false;
    return jsonDecode(jsonEncode(_cart())) as T;
  }
}

class _SignedIn extends SessionNotifier {
  @override
  SessionState build() => const SessionState(user: {'id': 'u1', 'name': 'Neema', 'phone': '+255700000000'}, ready: true);
  @override
  Future<void> restore() async {}
}

Future<(ProviderContainer, _Api)> _pump(WidgetTester t, String location, {String? entry, bool applied = false}) async {
  t.view.physicalSize = const Size(390 * 3, 844 * 3);
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
  SharedPreferences.setMockInitialValues({'sw.welcomed': true, 'sw.categoriesHintSeen': true, 'sw.categoriesOpened': true, 'sw.heroPeeked': true});
  final prefs = await SharedPreferences.getInstance();
  final api = _Api(TokenStore(), entry: entry, applied: applied);
  final c = ProviderContainer(overrides: [prefsProvider.overrideWithValue(prefs), apiProvider.overrideWithValue(api), sessionProvider.overrideWith(_SignedIn.new)]);
  await t.pumpWidget(UncontrolledProviderScope(container: c, child: const SmartWearApp()));
  await t.pump();
  c.read(routerProvider).go(location);
  await _settle(t);
  return (c, api);
}

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 10; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await t.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _teardown(WidgetTester t, ProviderContainer c) async {
  await t.pumpWidget(const SizedBox());
  c.dispose();
  await t.pump(const Duration(seconds: 5));
}

final _field = find.byKey(const ValueKey('promo-field'));
final _line = find.byKey(const ValueKey('promo-applied'));

void main() {
  swImageProvider = (_) => MemoryImage(base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMB/6X6N2cAAAAASUVORK5CYII='));

  testWidgets('default (hidden): no promo box in the Bag', (t) async {
    final (c, _) = await _pump(t, '/bag');
    expect(find.text('Subtotal'), findsWidgets);
    expect(_field, findsNothing);
    expect(find.text('Promo code'), findsNothing);
    await _teardown(t, c);
  });

  testWidgets('an applied promo still shows as a summary line, and × removes it', (t) async {
    final (c, api) = await _pump(t, '/bag', applied: true);
    expect(_line, findsOneWidget);
    expect(find.text('Promo WELCOME10'), findsOneWidget);
    expect(find.textContaining('5,000'), findsWidgets);
    await t.tap(find.bySemanticsLabel('Remove promo WELCOME10'));
    await _settle(t);
    expect(api.applied, isFalse);
    expect(_line, findsNothing);
    await _teardown(t, c);
  });

  testWidgets('a promo link (/bag?promo=CODE) applies the code and says so', (t) async {
    final (c, api) = await _pump(t, '/bag?promo=welcome10');
    expect(api.posts['/cart/promo'], {'code': 'WELCOME10'});
    expect(find.text('Code applied'), findsOneWidget);
    expect(_line, findsOneWidget);
    await _teardown(t, c);
  });

  testWidgets('"bag" mode: the box is in the Bag', (t) async {
    final (c, _) = await _pump(t, '/bag', entry: 'bag');
    // The box sits after the bag lines: below the fold with three 4:5 lines, so the lazy list builds it on scroll.
    await t.dragUntilVisible(_field, find.byType(ListView).first, const Offset(0, -200));
    await _settle(t);
    expect(_field, findsOneWidget);
    await _teardown(t, c);
  });

  testWidgets('"checkout" mode: none in the Bag; "Have a code?" in Checkout expands to the box', (t) async {
    final (c, _) = await _pump(t, '/bag', entry: 'checkout');
    expect(_field, findsNothing);
    c.read(routerProvider).go('/checkout');
    await _settle(t);
    final have = find.byKey(const ValueKey('promo-have-code'));
    await t.scrollUntilVisible(have, 200, scrollable: find.byType(Scrollable).first);
    expect(_field, findsNothing);
    await t.ensureVisible(have);
    await t.pump(const Duration(milliseconds: 300));
    await t.tap(have);
    await _settle(t);
    expect(_field, findsOneWidget);
    await _teardown(t, c);
  });
}
