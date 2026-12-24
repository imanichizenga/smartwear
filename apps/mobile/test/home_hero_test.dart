// Home hero: one full-width slide at a time (no peeking neighbour text), story-style progress, pause on touch, loop.
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'package:smartwear/features/home/hero_film.dart';
import 'package:smartwear/features/discover/discover_screen.dart';
import 'package:smartwear/features/shared/video_sources.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smartwear/app.dart';
import 'package:smartwear/features/product/product_screen.dart';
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
  final Json? home;
  _Api(TokenStore t, this.home) : super(t, dio: Dio());
  @override
  Future<T> get<T>(String path, {Map<String, dynamic>? query}) async {
    final Object body = switch (path) {
      '/home' => home ?? _home(),
      '/looks' => {
        'items': [
          for (final id in query?['cursor'] == null ? ['first', 'second'] : ['target'])
            {
              'id': id, 'caption': id, 'media': {'type': 'VIDEO', 'url': 'https://example.org/$id.mp4'},
              if (id == 'target') 'tags': [
                {'product': {'id': 'zuri', 'slug': 'zuri-linen-maxi-dress', 'title': 'Zuri dress'}},
              ],
            },
        ],
        if (query?['cursor'] == null) 'nextCursor': 'page-2',
      },
      '/products/zuri-linen-maxi-dress' => jsonDecode(File('test/fixtures/product_zuri.json').readAsStringSync()),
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

Future<ProviderContainer> _pump(WidgetTester t, {double width = 390, Json? home}) async {
  resetCategoriesNudge();
  t.view.physicalSize = Size(width * 3, 844 * 3);
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
  SharedPreferences.setMockInitialValues({'sw.welcomed': true, 'sw.categoriesHintSeen': true, 'sw.categoriesOpened': true, 'sw.heroPeeked': true});
  final prefs = await SharedPreferences.getInstance();
  final c = ProviderContainer(overrides: [prefsProvider.overrideWithValue(prefs), apiProvider.overrideWithValue(_Api(TokenStore(), home)), sessionProvider.overrideWith(_SignedIn.new)]);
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

  test('short clips use progressive video, a unique small rendition, then HLS', () {
    final urls = videoSources({
      'url': 'https://example.org/540.mp4',
      'hlsUrl': 'https://example.org/video.m3u8',
      'sources': {
        'mp4': [
          {'width': 540, 'url': 'https://example.org/540.mp4'},
          {'width': 360, 'url': 'https://example.org/360.mp4'},
          {'width': 360, 'url': 'https://example.org/360.mp4'},
        ],
      },
    });
    expect(urls.map((u) => u.path), ['/540.mp4', '/360.mp4', '/video.m3u8']);
  });

  testWidgets('the Stories arrow reveals more looks on a narrow phone', (t) async {
    final c = await _pump(t, width: 360, home: {
      'sections': [
        {'type': 'stories', 'id': 'stories', 'items': [
          for (var i = 0; i < 14; i++) {'id': 's$i', 'title': 'Denim $i', 'items': <Json>[]},
        ]},
      ],
    });
    final row = find.byKey(const ValueKey('story-s3'));
    final start = t.getTopLeft(row).dx;
    await t.tap(find.bySemanticsLabel('More').first);
    await _advance(t, 600);
    expect(t.getTopLeft(row).dx, lessThan(start - 100));
    await _teardown(t, c);
  });

  testWidgets('Shop this look opens the exact look linked by a story', (t) async {
    final previous = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = _FilmPlatform();
    addTearDown(() => VideoPlayerPlatform.instance = previous);
    final c = await _pump(t, width: 360, home: {
      'sections': [
        {'type': 'stories', 'id': 'stories', 'items': [
          {'id': 's1', 'title': 'Denim', 'items': [
            {'media': {'type': 'IMAGE', 'url': 'https://example.org/photo.jpg'}, 'link': {'type': 'look', 'id': 'target'}},
          ]},
        ]},
      ],
    });
    await t.tap(find.byKey(const ValueKey('story-s1')));
    await _advance(t, 500);
    await t.tap(find.text('Shop this look'));
    await _advance(t, 1600);
    final active = t.widgetList<LookPage>(find.byType(LookPage)).where((page) => page.active);
    expect(active.single.look.str('id'), 'target');
    await _teardown(t, c);
  });

  for (final count in [1, 2]) {
    testWidgets('Shop this look reaches product sizes from a story with $count tagged products', (t) async {
      final c = await _pump(t, width: 360, home: {
        'sections': [
          {'type': 'stories', 'id': 'stories', 'items': [
            {'id': 's1', 'title': 'Denim', 'items': [
              {
                'media': {'type': 'IMAGE', 'url': 'https://example.org/photo.jpg'},
                'link': {'type': 'look', 'id': 'target'},
                'products': [
                  {'id': 'zuri', 'slug': 'zuri-linen-maxi-dress', 'title': 'Zuri dress'},
                  if (count > 1) {'id': 'second', 'slug': 'second', 'title': 'Second product'},
                ],
              },
            ]},
          ]},
        ],
      });
      await t.tap(find.byKey(const ValueKey('story-s1')));
      await _advance(t, 500);
      await t.tap(find.text('Shop this look'));
      await _advance(t, 500);
      if (count > 1) {
        await t.tap(find.descendant(of: find.byType(BottomSheet), matching: find.byType(SwImage)).first);
        await _advance(t, 1000);
      }
      expect(t.widget<ProductScreen>(find.byType(ProductScreen)).slug, 'zuri-linen-maxi-dress');
      expect(find.byType(BottomSheet, skipOffstage: false), findsNothing);
      await _teardown(t, c);
    });
  }

  testWidgets('selecting a product dismisses Shop this look before navigating and on return', (t) async {
    final previous = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = _FilmPlatform();
    addTearDown(() => VideoPlayerPlatform.instance = previous);
    final c = await _pump(t);
    final router = c.read(routerProvider);
    router.go('/discover?look=target');
    await _advance(t, 1600);
    await t.tap(find.text('Shop this look · 1'));
    await _advance(t, 500);
    expect(find.byType(BottomSheet), findsOneWidget);
    await t.tap(find.descendant(of: find.byType(BottomSheet), matching: find.byType(SwImage)).first);
    await _advance(t, 1200);
    expect(t.widget<ProductScreen>(find.byType(ProductScreen)).slug, 'zuri-linen-maxi-dress');
    expect(find.byType(BottomSheet, skipOffstage: false), findsNothing);
    router.pop();
    await _advance(t, 800);
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('Shop this look · 1'), findsOneWidget);
    await _teardown(t, c);
  });

  testWidgets('a later look opens at its video without playing the first page', (t) async {
    final platform = _FilmPlatform();
    final previous = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = platform;
    addTearDown(() => VideoPlayerPlatform.instance = previous);
    final c = await _pump(t);
    c.read(routerProvider).go('/discover?look=target');
    await _advance(t, 1600);
    final active = t.widgetList<LookPage>(find.byType(LookPage)).where((page) => page.active);
    expect(active.single.look.str('id'), 'target');
    expect(platform.playing, isTrue);
    expect(platform.volume, 0);
    await _teardown(t, c);
  });

  testWidgets('a muted film reveals after the still, pauses and releases on a photo slide', (t) async {
    final platform = _FilmPlatform();
    final previous = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = platform;
    addTearDown(() => VideoPlayerPlatform.instance = previous);
    final home = _home();
    final items = home.list('sections').first.list('items');
    items.first['media'] = {'type': 'VIDEO', 'id': 'v', 'url': 'https://example.org/denim.mp4'};
    home['sections'] = [
      {'id': 'hero', 'type': 'hero', 'items': items, 'autoAdvanceMs': 7500},
      {
        'id': 'stories', 'type': 'stories',
        'items': [
          {
            'id': 's', 'cover': {'type': 'IMAGE', 'id': 'photo', 'url': 'https://example.org/photo.jpg'},
            'items': [{'media': items.first['media']}],
          },
        ],
      },
    ];
    final c = await _pump(t, home: home);
    expect(platform.playing, isTrue);
    expect(platform.volume, 0);
    final film = find.byType(HeroFilm);
    expect(t.widget<HeroFilm>(film).photo?['id'], 'photo');
    final fade = find.descendant(of: film, matching: find.byType(AnimatedOpacity)).first;
    expect(t.widget<AnimatedOpacity>(fade).opacity, 1);
    platform.position = const Duration(seconds: 1);
    await _advance(t, 850);
    expect(t.widget<AnimatedOpacity>(fade).opacity, 0);
    expect(find.byKey(const ValueKey('hero-playback')), findsNothing);
    final hold = await t.startGesture(t.getCenter(film));
    await t.pump();
    expect(platform.playing, isFalse);
    final paused = _fill(t, 0);
    await _advance(t, 8000);
    expect(_fill(t, 0), paused);
    await hold.cancel();
    await t.pump();
    expect(platform.playing, isTrue);
    await _advance(t, 350);
    await t.drag(find.byKey(const ValueKey('home-hero')), const Offset(-310, 0));
    await _advance(t, 1000);
    expect(_visibleTitles(t, 390), ['The linen edit']);
    // Allow the player to finish cancelling its platform stream outside the fake clock.
    await t.runAsync(() => Future<void>.delayed(Duration.zero));
    await t.pump();
    expect(platform.released, isTrue);
    await _teardown(t, c);
  });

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

class _FilmPlatform extends VideoPlayerPlatform {
  bool playing = false;
  bool released = false;
  double volume = 1;
  Duration position = Duration.zero;

  @override
  Future<void> init() async {}
  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async => 1;
  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => Stream.value(
    VideoEvent(eventType: VideoEventType.initialized, size: const Size(540, 960), duration: const Duration(seconds: 20)),
  );
  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const SizedBox.expand();
  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {}
  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}
  @override
  Future<void> setVolume(int playerId, double volume) async => this.volume = volume;
  @override
  Future<void> pause(int playerId) async => playing = false;
  @override
  Future<void> play(int playerId) async => playing = true;
  @override
  Future<Duration> getPosition(int playerId) async => position;
  @override
  Future<void> dispose(int playerId) async => released = true;
}
