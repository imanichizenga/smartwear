// Home hero: one full-width slide at a time (no peeking neighbour text), story-style progress, pause on touch, loop.
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smartwear/app.dart';
import 'package:roj_flutter/core/api.dart';
import 'package:smartwear/state/providers.dart';
import 'package:smartwear/features/home/categories_menu.dart' show resetCategoriesNudge;
import 'package:smartwear/router.dart';
import 'package:roj_flutter/ui/sw_image.dart';

const _titles = ['Denim days', 'The linen edit', 'Discover beauty'];

Json _home() => {
      'sections': [
        {
          'id': 'hero',
          'type': 'hero',
          'autoAdvanceMs': 3000,
          'items': [
            for (final (i, t) in _titles.indexed) {'id': 'b$i', 'title': t, 'eyebrow': 'New', 'subtitle': 'Sub $i', 'ctaLabel': 'Shop', 'media': null, 'link': null},
          ],
        },
      ],
    };

class _Api extends Api {
  _Api(TokenStore t) : super(t, dio: Dio());
  @override
  Future<T> get<T>(String path, {Map<String, dynamic>? query}) async {
    final Object body = switch (path) {
      '/home' => _home(),
      '/cart' => {'itemCount': 0, 'items': <Object>[]},
      '/wishlist' => {'boards': <Object>[], 'productIds': <Object>[]},
      _ => <String, dynamic>{'items': <Object>[]},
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

Future<ProviderContainer> _pump(WidgetTester t, {double width = 390}) async {
  resetCategoriesNudge();
  t.view.physicalSize = Size(width * 3, 844 * 3);
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
  SharedPreferences.setMockInitialValues({'sw.welcomed': true, 'sw.categoriesHintSeen': true, 'sw.categoriesOpened': true, 'sw.heroPeeked': true});
  final prefs = await SharedPreferences.getInstance();
  final c = ProviderContainer(overrides: [prefsProvider.overrideWithValue(prefs), apiProvider.overrideWithValue(_Api(TokenStore())), sessionProvider.overrideWith(_SignedIn.new)]);
  await t.pumpWidget(UncontrolledProviderScope(container: c, child: const SmartWearApp()));
  await t.pump();
  c.read(routerProvider).go('/');
  for (var i = 0; i < 8; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await t.pump(const Duration(milliseconds: 100));
  }
  return c;
}

Future<void> _teardown(WidgetTester t, ProviderContainer c) async {
  await t.pumpWidget(const SizedBox());
  c.dispose();
  await t.pump(const Duration(seconds: 8));
}

/// Titles whose text is at least partly on screen (and not faded out).
List<String> _visibleTitles(WidgetTester t, double width) => [
      for (final title in _titles)
        for (final e in find.text(title).evaluate())
          if (() {
            final r = t.getRect(find.byWidget(e.widget));
            final faded = e.findAncestorWidgetOfExactType<AnimatedOpacity>()?.opacity == 0;
            return r.right > 0 && r.left < width && !faded;
          }())
            title,
    ];

Future<void> _advance(WidgetTester t, int ms) async {
  for (var i = 0; i < ms ~/ 50; i++) {
    await t.pump(const Duration(milliseconds: 50));
  }
}

double _fill(WidgetTester t, int i) => t.widget<FractionallySizedBox>(find.byKey(ValueKey('hero-fill-$i'))).widthFactor!;

void main() {
  swImageProvider = (_) => MemoryImage(base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMB/6X6N2cAAAAASUVORK5CYII='));

  for (final w in [360.0, 390.0]) {
    testWidgets('at ${w.round()} dp only one slide (and its text) shows at rest, full width inside the margins', (t) async {
      final c = await _pump(t, width: w);
      expect(_visibleTitles(t, w), ['Denim days']);
      final pv = t.getRect(find.byKey(const ValueKey('home-hero')));
      expect(pv.width, w);
      await _advance(t, 3000 + 600);
      expect(_visibleTitles(t, w), ['The linen edit']);
      await _teardown(t, c);
    });
  }

  testWidgets('the active bar fills over autoAdvanceMs; finished bars are full, upcoming empty', (t) async {
    final c = await _pump(t);
    final a = _fill(t, 0);
    await _advance(t, 1500);
    final b = _fill(t, 0);
    expect(b, greaterThan(a));
    expect(b - a, closeTo(0.5, 0.08));
    expect(_fill(t, 1), 0);
    await _advance(t, 1500 + 600);
    expect(_visibleTitles(t, 390), ['The linen edit']);
    expect(_fill(t, 0), 1);
    expect(_fill(t, 1), lessThan(0.5));
    await _teardown(t, c);
  });

  testWidgets('auto-advance pauses while a finger is down', (t) async {
    final c = await _pump(t);
    final g = await t.startGesture(t.getCenter(find.byKey(const ValueKey('home-hero'))));
    await _advance(t, 500);
    final held = _fill(t, 0);
    await _advance(t, 5000);
    expect(_fill(t, 0), held);
    expect(_visibleTitles(t, 390), ['Denim days']);
    await g.up();
    await _advance(t, 3000 + 600);
    expect(_visibleTitles(t, 390), ['The linen edit']);
    await _teardown(t, c);
  });

  testWidgets('tapping a bar jumps there; the last slide loops forward to the first', (t) async {
    final c = await _pump(t);
    await t.tap(find.byKey(const ValueKey('hero-bar-2')));
    await _advance(t, 600);
    expect(_visibleTitles(t, 390), ['Discover beauty']);
    final page = t.widget<PageView>(find.byKey(const ValueKey('home-hero'))).controller!.page!;
    await _advance(t, 3000 + 600);
    expect(_visibleTitles(t, 390), ['Denim days']);
    // Forward, not rewound through the others.
    expect(t.widget<PageView>(find.byKey(const ValueKey('home-hero'))).controller!.page, page + 1);
    expect(_fill(t, 1), 0);
    await _teardown(t, c);
  });
}
