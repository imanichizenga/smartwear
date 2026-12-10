import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:roj_flutter/brand/a_loader.dart';
import 'package:roj_flutter/brand/animated_webp.dart';
import 'package:roj_flutter/brand/brand.dart';
import 'package:roj_flutter/brand/wordmark.dart';
import 'package:roj_flutter/design/theme.dart';
import 'package:roj_flutter/l10n/strings.dart';

const _atelier = Brand(version: BrandVersion.atelier, name: 'SmartWear');

Widget _app(Brand brand, Widget child, {bool reduceMotion = false}) => MaterialApp(
      theme: buildTheme(Brightness.light),
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduceMotion),
        child: BrandScope(brand: brand, child: Scaffold(body: Center(child: child))),
      ),
    );

void main() {
  group('Brand.fromBranding', () {
    test('defaults to Room Of Jeans', () {
      expect(Brand.fromBranding(null).isRoj, isTrue);
      expect(Brand.fromBranding(const {}).name, 'Room Of Jeans');
      expect(Brand.fromBranding(const {'brandVersion': 'nonsense'}).isRoj, isTrue);
    });

    test('built-in names follow the version, a typed name wins', () {
      expect(Brand.fromBranding(const {'brandVersion': 'atelier', 'storeName': 'Room Of Jeans'}).name, 'SmartWear');
      expect(Brand.fromBranding(const {'brandVersion': 'roomofjeans', 'storeName': 'SmartWear'}).name, 'Room Of Jeans');
      expect(Brand.fromBranding(const {'brandVersion': 'atelier', 'storeName': '  '}).name, 'SmartWear');
      expect(Brand.fromBranding(const {'brandVersion': 'atelier', 'storeName': 'Mama Shop'}).name, 'Mama Shop');
    });

    test('override URLs', () {
      final b = Brand.fromBranding(const {'brandMedia': {'intro': 'https://cdn/x.webp', 'loader': '', 'logo': null}});
      expect(b.introUrl, 'https://cdn/x.webp');
      expect(b.loaderUrl, isNull);
      expect(b.logoUrl, isNull);
    });

    test('cold start reads the cached config; corrupt cache falls back', () {
      expect(cachedBrand(jsonEncode({'branding': {'brandVersion': 'atelier'}})).isRoj, isFalse);
      expect(cachedBrand('{not json').isRoj, isTrue);
      expect(cachedBrand(null).isRoj, isTrue);
    });
  });

  test('loader file: smallest sharp variant, capped at the largest', () {
    expect(Brand.loaderAsset(24, 2), RojAssets.loaders[48]);
    expect(Brand.loaderAsset(24, 3), RojAssets.loaders[96]);
    expect(Brand.loaderAsset(96, 2), RojAssets.loaders[192]);
    expect(Brand.loaderAsset(96, 4), RojAssets.loaders[192]);
  });

  test('{{brand}} resolves to the current brand name', () {
    S.brand = 'Room Of Jeans';
    expect(S('en')('brand.name'), 'Room Of Jeans');
    S.brand = 'SmartWear';
    expect(S('en')('brand.name'), 'SmartWear');
    S.brand = 'Room Of Jeans';
  });

  group('BrandWordmark', () {
    testWidgets('classic brand: plain SMARTWEAR', (t) async {
      await t.pumpWidget(_app(_atelier, BrandWordmark(style: const TextStyle(fontSize: 13))));
      expect(find.text('SMARTWEAR'), findsOneWidget);
      expect(find.byType(ShaderMask), findsNothing);
    });

    testWidgets('Room Of Jeans: gold name, also with Reduce Motion', (t) async {
      await t.pumpWidget(_app(Brand.fallback, BrandWordmark(style: const TextStyle(fontSize: 13))));
      expect(find.text('ROOM OF JEANS'), findsOneWidget);
      expect(find.byType(ShaderMask), findsWidgets);
      await t.pump(const Duration(seconds: 1));
      await t.pump(const Duration(seconds: 1));
      expect(find.text('ROOM OF JEANS'), findsOneWidget);
      await t.pumpWidget(_app(Brand.fallback, BrandWordmark(style: const TextStyle(fontSize: 13)), reduceMotion: true));
      expect(find.text('ROOM OF JEANS'), findsOneWidget);
    });
  });

  group('ALoader', () {
    testWidgets('classic brand draws the Atelier A', (t) async {
      await t.pumpWidget(_app(_atelier, const ALoader(size: ALoaderSize.lg)));
      expect(find.byType(CustomPaint), findsWidgets);
      expect(find.byType(AnimatedWebp), findsNothing);
    });

    testWidgets('Room Of Jeans: animated loader in the same box; still mark with Reduce Motion', (t) async {
      await t.pumpWidget(_app(Brand.fallback, const ALoader(size: ALoaderSize.md)));
      expect(find.byType(AnimatedWebp), findsOneWidget);
      expect(t.getSize(find.byType(ALoader)), const Size.square(24));
      await t.pumpWidget(_app(Brand.fallback, const ALoader(size: ALoaderSize.md), reduceMotion: true));
      expect(find.byType(AnimatedWebp), findsNothing);
      expect(find.byType(Image), findsOneWidget);
    });
  });

  testWidgets('AnimatedWebp plays the bundled intro once and reports completion', (t) async {
    var done = false;
    await t.runAsync(() async {
      await t.pumpWidget(_app(Brand.fallback, AnimatedWebp(source: const WebpSource.asset(RojAssets.intro), size: 64, loop: false, skipToEnd: true, onComplete: () => done = true)));
      for (var i = 0; i < 50 && !done; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await t.pump();
      }
    });
    expect(done, isTrue);
    expect(find.byType(RawImage), findsOneWidget);
  });

  test('brand assets are declared in pubspec', () {
    expect(RojAssets.intro, startsWith('assets/brand/roomofjeans/'));
    expect(RojAssets.splashBox, 152);
  });
}
