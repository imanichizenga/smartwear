// Home header categories menu: the hanger replaces the bell; parents open the drawer, leaves show our loader in
// the row and then open their list; menu style hides the inline row; the Profile tab carries the unread dot.
import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smartwear/app.dart';
import 'package:roj_flutter/brand/a_loader.dart';
import 'package:roj_flutter/core/api.dart';
import 'package:smartwear/state/providers.dart';
import 'package:roj_flutter/l10n/strings.dart';
import 'package:smartwear/features/home/category_bar.dart';
import 'package:smartwear/features/home/categories_menu.dart' show resetCategoriesNudge;
import 'package:smartwear/features/product/product_list_screen.dart';
import 'package:smartwear/router.dart';
import 'package:roj_flutter/ui/icons.dart';
import 'package:roj_flutter/ui/sw_image.dart';

Json _cat(String slug, String name, {String icon = 'shirt', List<Json> children = const []}) => {
      'id': 'id-$slug',
      'slug': slug,
      'name': name,
      'image': null,
      'icon': icon,
      'productCount': 3,
      'hasChildren': children.isNotEmpty,
      'childCount': children.length,
      'children': children,
    };

final _women = _cat('women', 'Women', children: [_cat('dresses', 'Dresses'), _cat('tops', 'Tops')]);
final _shoes = _cat('shoes', 'Shoes', icon: 'footprints');

Json _home({String style = 'menu'}) => {
      'sections': [
        {
          'id': 'bar',
          'type': 'category_bar',
          'style': style,
          'showAll': true,
          'quickFilters': ['new_in', 'best_sellers', 'sale'],
          'items': [_women, _shoes],
          'menuGroups': [
            {'label': null, 'items': [{'kind': 'category', ..._women}]},
            {'label': null, 'items': [{'kind': 'category', ..._shoes}]},
            {'label': null, 'items': [for (final k in ['new_in', 'sale', 'all_categories']) {'kind': 'link', 'key': k}]},
          ],
        },
      ],
    };

class _Api extends Api {
  _Api(TokenStore t, {required this.home, this.unread = 0}) : super(t, dio: Dio());
  final Json home;
  final int unread;
  Completer<void> products = Completer<void>()..complete();

  @override
  Future<T> get<T>(String path, {Map<String, dynamic>? query}) async {
    final Object body = switch (path) {
      '/home' => home,
      '/categories' => {'items': [_women, _shoes]},
      '/notifications/unread-count' => {'unread': unread},
      '/products' => await products.future.then((_) => {'items': <Object>[], 'nextCursor': null, 'total': 0}),
      '/cart' => {'itemCount': 0, 'items': <Object>[]},
      '/wishlist' => {'boards': <Object>[], 'productIds': <Object>[]},
      _ => <String, dynamic>{},
    };
    return jsonDecode(jsonEncode(body)) as T;
  }

  @override
  Future<T> post<T>(String path, [Object? body, Map<String, String>? headers]) async => <String, dynamic>{} as T;
}

class _SignedIn extends SessionNotifier {
  @override
  SessionState build() => const SessionState(user: {'id': 'u1', 'name': 'Neema'}, ready: true);
  @override
  Future<void> restore() async {}
}

Future<(ProviderContainer, _Api)> _pump(WidgetTester t, {String style = 'menu', int unread = 0, bool hintSeen = true, bool opened = false, int sessions = 0, double width = 390, double textScale = 1}) async {
  resetCategoriesNudge();
  t.view.physicalSize = Size(width * 3, 844 * 3);
  t.view.devicePixelRatio = 3;
  t.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(t.view.reset);
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
  SharedPreferences.setMockInitialValues({'sw.welcomed': true, 'sw.categoriesHintSeen': hintSeen, 'sw.categoriesOpened': opened, 'sw.categoriesSessions': sessions, 'sw.heroPeeked': true});
  final prefs = await SharedPreferences.getInstance();
  final api = _Api(TokenStore(), home: _home(style: style), unread: unread);
  final c = ProviderContainer(overrides: [
    prefsProvider.overrideWithValue(prefs),
    apiProvider.overrideWithValue(api),
    sessionProvider.overrideWith(_SignedIn.new),
  ]);
  await t.pumpWidget(UncontrolledProviderScope(container: c, child: const SmartWearApp()));
  await t.pump();
  c.read(routerProvider).go('/');
  await _settle(t);
  return (c, api);
}

Future<void> _settle(WidgetTester t, {int rounds = 8}) async {
  for (var i = 0; i < rounds; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await t.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _teardown(WidgetTester t, ProviderContainer c) async {
  await t.pumpWidget(const SizedBox());
  c.dispose();
  await t.pump(const Duration(seconds: 5));
}

final _hanger = find.byKey(const ValueKey('categories-menu-button'));
final _menu = find.text('SHOP BY CATEGORY');

void main() {
  swImageProvider = (_) => MemoryImage(base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMB/6X6N2cAAAAASUVORK5CYII='));

  testWidgets('header: wishlist + hanger, no bell', (t) async {
    final (c, _) = await _pump(t);
    expect(_hanger, findsOneWidget);
    expect(find.byIcon(Ic.bell), findsNothing);
    expect(find.bySemanticsLabel('Notifications'), findsNothing);
    await _teardown(t, c);
  });

  testWidgets('menu opens from the hanger and closes with ×, the barrier and back', (t) async {
    final (c, _) = await _pump(t);
    await t.tap(_hanger);
    await _settle(t, rounds: 3);
    expect(_menu, findsOneWidget);
    expect(find.text('Women'), findsOneWidget);
    expect(find.text('All categories'), findsOneWidget);
    // × (the same button) closes it.
    await t.tap(_hanger);
    await _settle(t, rounds: 3);
    expect(_menu, findsNothing);
    // Barrier tap closes it.
    await t.tap(_hanger);
    await _settle(t, rounds: 3);
    await t.tap(find.byKey(const ValueKey('categories-menu-barrier')), warnIfMissed: false);
    await _settle(t, rounds: 3);
    expect(_menu, findsNothing);
    // Android back closes it.
    await t.tap(_hanger);
    await _settle(t, rounds: 3);
    await t.binding.handlePopRoute();
    await _settle(t, rounds: 3);
    expect(_menu, findsNothing);
    await _teardown(t, c);
  });

  testWidgets('a › row closes the menu and opens the subcategory drawer', (t) async {
    final (c, _) = await _pump(t);
    await t.tap(_hanger);
    await _settle(t, rounds: 3);
    expect(find.bySemanticsLabel('Women, has subcategories'), findsOneWidget);
    await t.tap(find.text('Women'));
    await _settle(t, rounds: 6);
    expect(_menu, findsNothing);
    expect(find.text('Dresses'), findsOneWidget);
    expect(find.text('View all Women'), findsOneWidget);
    await _teardown(t, c);
  });

  testWidgets('a leaf row shows our loader in place of its icon, then opens the list', (t) async {
    final (c, api) = await _pump(t);
    api.products = Completer<void>();
    await t.tap(_hanger);
    await _settle(t, rounds: 3);
    await t.tap(find.text('Shoes'));
    await t.pump(const Duration(milliseconds: 100));
    expect(find.descendant(of: find.byKey(const ValueKey('menu-id-shoes')), matching: find.byType(ALoader)), findsOneWidget);
    expect(_menu, findsOneWidget);
    api.products.complete();
    await _settle(t, rounds: 8);
    expect(_menu, findsNothing);
    expect(t.widget<ProductListScreen>(find.byType(ProductListScreen)).category, 'shoes');
    await _teardown(t, c);
  });

  testWidgets('menu style hides the inline category row', (t) async {
    final (c, _) = await _pump(t);
    expect(find.byType(CategoryBar), findsNothing);
    await _teardown(t, c);
  });

  testWidgets('chips style still shows the inline row (and the hanger)', (t) async {
    final (c, _) = await _pump(t, style: 'chips');
    expect(find.byType(CategoryBar), findsOneWidget);
    expect(_hanger, findsOneWidget);
    await _teardown(t, c);
  });

  testWidgets('Profile tab dot appears while notifications are unread', (t) async {
    final (c, _) = await _pump(t, unread: 3);
    final dot = find.byKey(const ValueKey('tab-dot')).last;
    expect(t.widget<AnimatedScale>(dot).scale, 1);
    expect(find.bySemanticsLabel(RegExp('3 unread')), findsOneWidget);
    await _teardown(t, c);
  });

  testWidgets('no dot when everything is read', (t) async {
    final (c, _) = await _pump(t);
    expect(t.widget<AnimatedScale>(find.byKey(const ValueKey('tab-dot')).last).scale, 0);
    await _teardown(t, c);
  });

  testWidgets('the hanger swings with a gold halo to invite a tap; opening the menu stops it for good', (t) async {
    final (c, _) = await _pump(t);
    dynamic painter() => (t.widget(find.descendant(of: _hanger, matching: find.byType(CustomPaint)).first) as CustomPaint).painter;
    expect(painter().swing, 0.0);
    await t.pump(const Duration(milliseconds: 1600)); // 2.2 s after Home appeared, with the settle time
    await t.pump(const Duration(milliseconds: 300));
    expect((painter().swing as double).abs(), greaterThan(0.01));
    expect(painter().halo as double, greaterThan(0));
    await t.pump(const Duration(milliseconds: 1500));
    expect(painter().swing, 0.0); // back at rest
    await t.tap(_hanger);
    await _settle(t, rounds: 3);
    expect(c.read(prefsProvider).getBool('sw.categoriesOpened'), isTrue);
    await _teardown(t, c);
  });

  testWidgets('after the menu has been opened once, the swing is quiet (no halo)', (t) async {
    final (c, _) = await _pump(t, opened: true);
    dynamic painter() => (t.widget(find.descendant(of: _hanger, matching: find.byType(CustomPaint)).first) as CustomPaint).painter;
    await t.pump(const Duration(milliseconds: 1600));
    await t.pump(const Duration(milliseconds: 300));
    expect((painter().swing as double).abs(), greaterThan(0.01));
    expect(painter().halo, 0.0);
    await _teardown(t, c);
  });

  testWidgets('no hint in the first sessions: the label explains the button', (t) async {
    final (c, _) = await _pump(t, hintSeen: false);
    expect(find.text('Categories are here'), findsNothing);
    expect(c.read(prefsProvider).getInt('sw.categoriesSessions'), 1);
    await _teardown(t, c);
  });

  testWidgets('one-time hint after 2 sessions without opening, gone after a tap and never again', (t) async {
    final (c, _) = await _pump(t, hintSeen: false, sessions: 2);
    expect(find.text('Categories are here'), findsOneWidget);
    await t.tapAt(const Offset(200, 600));
    await t.pump();
    expect(find.text('Categories are here'), findsNothing);
    expect(c.read(prefsProvider).getBool('sw.categoriesHintSeen'), isTrue);
    await _teardown(t, c);
  });

  testWidgets('labelled header: Categories and Wishlist under their icons, "Close" while open, no caret', (t) async {
    final (c, _) = await _pump(t);
    final cat = find.byKey(const ValueKey('categories-label'));
    expect(find.descendant(of: cat, matching: find.text('Categories')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('wishlist-label')), matching: find.text('Wishlist')), findsOneWidget);
    // The label sits under the icon, and the button keeps a 44 × 44 hit area.
    final btn = t.getRect(_hanger);
    expect(btn.width, greaterThanOrEqualTo(44));
    expect(btn.height, greaterThanOrEqualTo(44));
    expect(t.getRect(cat).top, greaterThan(t.getRect(find.byKey(const ValueKey('hanger'))).bottom - 1));
    await t.tap(_hanger);
    await _settle(t);
    expect(find.descendant(of: cat, matching: find.text('Close')), findsOneWidget);
    await _teardown(t, c);
  });

  for (final (w, ts) in [(360.0, 1.3), (360.0, 1.0), (390.0, 1.3)]) {
    testWidgets('header fits at ${w.round()} dp / text ${ts}x: labels on one line, nothing overflows', (t) async {
      final (c, _) = await _pump(t, width: w, textScale: ts);
      expect(t.takeException(), isNull);
      for (final k in ['categories-label', 'wishlist-label']) {
        final r = t.getRect(find.byKey(ValueKey(k)));
        expect(r.height, lessThan(10.5 * 1.15 * 1.2 * 1.5), reason: '$k wrapped');
        expect(r.right, lessThanOrEqualTo(w));
      }
      await _teardown(t, c);
    });
  }

  testWidgets('Swahili labels: Aina, Vipendwa', (t) async {
    final (c, _) = await _pump(t);
    c.read(localeProvider.notifier).set('sw');
    await _settle(t);
    expect(find.text('Aina'), findsOneWidget);
    expect(find.text('Vipendwa'), findsOneWidget);
    await _teardown(t, c);
  });
}
