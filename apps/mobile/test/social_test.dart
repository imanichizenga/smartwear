import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:roj_flutter/design/theme.dart';
import 'package:roj_flutter/l10n/strings.dart';
import 'package:smartwear/ui/social.dart';

/// Fails on main since before M4 (see docs/DECISIONS.md, "Known-failing customer tests"); CI runs it non-blocking.

Widget _app(Widget child, {Brightness b = Brightness.light, bool reduceMotion = false, String locale = 'en'}) {
  final c = ProviderContainer();
  c.read(localeProvider.notifier).set(locale);
  return UncontrolledProviderScope(
    container: c,
    child: MaterialApp(
      theme: buildTheme(b),
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduceMotion),
        child: Scaffold(body: Center(child: child)),
      ),
    ),
  );
}

void main() {
  test('sourceOf maps the payload source (missing → editorial)', () {
    expect(sourceOf({'source': 'instagram'}), SocialSource.instagram);
    expect(sourceOf({'source': 'whatsapp'}), SocialSource.whatsapp);
    expect(sourceOf({'source': 'editorial'}), SocialSource.editorial);
    expect(sourceOf(const {}), SocialSource.editorial);
  });

  test('ring colours per source; Instagram is red-dominant', () {
    final c = SwColors.light;
    expect(SocialSource.instagram.ring(c), SwSourceGradients.instagramRing);
    expect(SocialSource.whatsapp.ring(c), SwSourceGradients.whatsappRing);
    expect(SocialSource.editorial.ring(c), [c.accent, c.accent]);
    final red = SwSourceGradients.instagramRing.where((x) => x == const Color(0xFFD62976)).length;
    expect(red, greaterThan(SwSourceGradients.instagramRing.length / 3));
    expect(SocialSource.whatsapp.solid(c), c.whatsappRing);
  });

  test('story labels: @handle, WhatsApp, editorial title', () {
    const s = S('en');
    expect(storyLabel(s, {'source': 'instagram', 'title': 'x', 'account': {'handle': 'roomofjeans'}}), '@roomofjeans');
    expect(storyLabel(s, {'source': 'whatsapp', 'title': 'x'}), 'WhatsApp');
    expect(storyLabel(s, {'title': 'Glow'}), 'Glow');
  });

  test('compact relative time, English and Swahili', () {
    final h2 = DateTime.now().subtract(const Duration(hours: 2, minutes: 5)).toIso8601String();
    expect(socialAgo(const S('en'), h2), '2h');
    expect(socialAgo(const S('sw'), h2), 'saa 2');
    expect(socialAgo(const S('en'), null), '');
  });

  for (final b in Brightness.values) {
    testWidgets('ring + badge render for every source and seen state (${b.name})', (t) async {
      await t.pumpWidget(_app(
        Row(mainAxisSize: MainAxisSize.min, children: [
          for (final src in SocialSource.values)
            for (final seen in [false, true])
              SizedBox.square(dimension: 68, child: SourceRing(source: src, seen: seen, child: const ColoredBox(color: Color(0xFF888888)))),
          const SourceBadge(SocialSource.instagram),
          const SourceBadge(SocialSource.whatsapp),
          const SourceBadge(SocialSource.facebook),
          const SourceBadge(SocialSource.editorial),
        ]),
        b: b,
      ));
      await t.pump(const Duration(seconds: 1));
      // One ring per source × seen/unseen (Facebook joined as a source in 04ec23f).
      expect(find.byType(SourceRing), findsNWidgets(SocialSource.values.length * 2));
      expect(find.bySemanticsLabel('Instagram'), findsOneWidget);
      expect(find.bySemanticsLabel('WhatsApp'), findsOneWidget);
      expect(find.bySemanticsLabel('Facebook'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }

  Future<int> tickers(WidgetTester t, {required SocialSource source, required bool seen, bool reduceMotion = false}) async {
    await t.pumpWidget(_app(SizedBox.square(dimension: 68, child: SourceRing(source: source, seen: seen, child: const SizedBox.expand())), reduceMotion: reduceMotion));
    await t.pump(const Duration(milliseconds: 300));
    return t.binding.transientCallbackCount;
  }

  testWidgets('unseen social ring shimmers', (t) async {
    expect(await tickers(t, source: SocialSource.instagram, seen: false), greaterThan(0));
  });
  testWidgets('no shimmer with Reduce Motion', (t) async {
    expect(await tickers(t, source: SocialSource.instagram, seen: false, reduceMotion: true), 0);
  });
  testWidgets('seen and editorial rings are still', (t) async {
    expect(await tickers(t, source: SocialSource.whatsapp, seen: true), 0);
  });
  testWidgets('editorial ring is still', (t) async {
    expect(await tickers(t, source: SocialSource.editorial, seen: false), 0);
  });

  testWidgets('caption expands with "more" and dims hashtags', (t) async {
    final long = List.filled(30, 'Weekend in wide-leg denim.').join(' ');
    await t.pumpWidget(_app(SizedBox(width: 300, child: SocialCaption('$long #denim', style: const TextStyle(fontSize: 14), dim: const Color(0xFF999999)))));
    expect(find.text('more', findRichText: true), findsOneWidget);
    await t.tap(find.text('more', findRichText: true));
    await t.pumpAndSettle();
    expect(find.text('less', findRichText: true), findsOneWidget);
  });

  testWidgets('Swahili "more" label', (t) async {
    final long = List.filled(30, 'Mtindo mpya.').join(' ');
    await t.pumpWidget(_app(SizedBox(width: 300, child: SocialCaption(long, style: const TextStyle(fontSize: 14), dim: const Color(0xFF999999))), locale: 'sw'));
    expect(find.text('zaidi', findRichText: true), findsOneWidget);
  });
}
