import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/api.dart';
import '../core/app_providers.dart';
import '../design/theme.dart';
import '../l10n/strings.dart';
import 'kit.dart';
import 'rows.dart';

// M10 §2 — legal documents in the apps. The documents themselves live on the public website (/legal/<slug>), which
// the apps open in the in-app browser; the API's /legal index gives their addresses, so the apps never hard-code
// the website.

/// The legal index in the current language: [{key, slug, title, version, updatedAt, draft, url}] + deleteUrl.
final legalIndexProvider = FutureProvider<Json>((ref) {
  final locale = ref.watch(localeProvider);
  return ref.watch(apiProvider).get<Json>('/legal', query: {'locale': locale});
});

/// Opens a legal document (by slug: privacy, terms, rider-terms, delivery-returns, cookies) in the in-app browser.
Future<void> openLegal(WidgetRef ref, String slug) async {
  try {
    final idx = await ref.read(legalIndexProvider.future);
    final url = idx
        .list('items')
        .where((d) => d.str('slug') == slug)
        .map((d) => d.str('url'))
        .firstOrNull;
    if (url == null || !url.startsWith('http')) return;
    await launchUrl(Uri.parse(url), mode: LaunchMode.inAppBrowserView);
  } on ApiException {
    // Offline: nothing to open. The row stays; tapping again later works.
  }
}

/// "By continuing you agree to the [Terms of Service] and [Privacy Policy]." — each [bracketed] part is a link to the
/// matching slug, in order.
class LegalConsentText extends ConsumerStatefulWidget {
  const LegalConsentText({
    super.key,
    this.messageKey = 'legal.consent',
    this.slugs = const ['terms', 'privacy'],
    this.textAlign = TextAlign.center,
    this.color,
    this.linkColor,
  });
  final String messageKey;
  final List<String> slugs;
  final TextAlign textAlign;

  /// Over a photo (the welcome screen): the text and link colours to use instead of muted / ink.
  final Color? color, linkColor;

  @override
  ConsumerState<LegalConsentText> createState() => _LegalConsentTextState();
}

class _LegalConsentTextState extends ConsumerState<LegalConsentText> {
  final _taps = <TapGestureRecognizer>[];

  @override
  void dispose() {
    for (final t in _taps) {
      t.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    final text = ref.s(widget.messageKey);
    for (final t in _taps) {
      t.dispose();
    }
    _taps.clear();
    final spans = <InlineSpan>[];
    var i = 0, link = 0;
    for (final m in RegExp(r'\[([^\]]+)\]').allMatches(text)) {
      if (m.start > i) spans.add(TextSpan(text: text.substring(i, m.start)));
      final slug = link < widget.slugs.length ? widget.slugs[link] : null;
      link++;
      final tap = TapGestureRecognizer()
        ..onTap = slug == null ? null : () => unawaited(openLegal(ref, slug));
      _taps.add(tap);
      spans.add(
        TextSpan(
          text: m[1],
          recognizer: tap,
          style: TextStyle(
            color: widget.linkColor ?? c.ink,
            fontWeight: FontWeight.w600,
            decoration: TextDecoration.underline,
            decorationColor: c.accent,
          ),
        ),
      );
      i = m.end;
    }
    if (i < text.length) spans.add(TextSpan(text: text.substring(i)));
    return Text.rich(
      TextSpan(children: spans),
      textAlign: widget.textAlign,
      style: context.type.caption.copyWith(color: widget.color ?? c.muted),
    );
  }
}

/// Profile → Legal: one row per document this app's users need.
class LegalRows extends ConsumerWidget {
  const LegalRows({super.key, required this.slugs});
  final List<String> slugs;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final titles = {
      'privacy': s('legal.privacy'),
      'terms': s('legal.terms'),
      'rider-terms': s('legal.riderTerms'),
      'delivery-returns': s('legal.deliveryReturns'),
      'cookies': s('legal.cookies'),
    };
    return RowGroup(
      children: [
        for (final slug in slugs)
          ProfileRow(
            key: ValueKey('legal-$slug'),
            icon: slug == 'privacy'
                ? Ic.shield
                : (slug == 'delivery-returns' ? Ic.package : Ic.info),
            label: titles[slug] ?? slug,
            trailing: Icon(Ic.externalLink, size: 16, color: context.sw.subtle),
            chevron: false,
            onTap: () => openLegal(ref, slug),
          ),
      ],
    );
  }
}

/// "We've updated our terms": once per app run, after a signed-in session is restored, if the Terms / Privacy Policy
/// (or the Rider terms) has a version this account hasn't accepted, a calm sheet lists them; Agree records it, Later
/// asks again next start. A fresh sign-in already records acceptance, so it never asks then.
///
/// Sits in MaterialApp.builder, above the router's Navigator: [navigatorContext] gives the context to open the sheet
/// in, and [canShow] says when the current screen allows it (not the splash, sign-in or a payment step).
class LegalUpdateGate extends ConsumerStatefulWidget {
  const LegalUpdateGate({
    super.key,
    required this.child,
    required this.navigatorContext,
    this.canShow,
  });
  final Widget child;
  final BuildContext? Function() navigatorContext;
  final bool Function()? canShow;

  @override
  ConsumerState<LegalUpdateGate> createState() => _LegalUpdateGateState();
}

class _LegalUpdateGateState extends ConsumerState<LegalUpdateGate> {
  bool _done = false;

  Future<void> _check() async {
    if (_done) return;
    _done = true;
    final app = ref.read(appKindProvider);
    final Json r;
    try {
      r = await ref
          .read(apiProvider)
          .get<Json>(
            '/me/legal',
            query: {'app': app, 'locale': ref.read(localeProvider)},
          );
    } on ApiException {
      return; // offline or signed out meanwhile: asks next start
    }
    final pending = r.list('pending');
    if (pending.isEmpty) return;
    // Wait (up to ~20 s) for a screen that allows it: past the splash, not mid-payment.
    for (
      var i = 0;
      i < 40 && mounted && !(widget.canShow?.call() ?? true);
      i++
    ) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    final ctx = widget.navigatorContext();
    if (!mounted ||
        ctx == null ||
        !ctx.mounted ||
        !ref.read(sessionProvider).signedIn)
      return;
    await showSwSheet<void>(
      ctx,
      builder: (_) => _TermsSheet(items: pending, app: app),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(sessionProvider, (prev, now) {
      if (_done || !now.signedIn) return;
      if (prev != null && prev.ready && !prev.signedIn) {
        _done =
            true; // a sign-in on this run: the current versions were accepted with it
        return;
      }
      if (now.ready) unawaited(_check());
    });
    final now = ref.read(sessionProvider);
    if (!_done && now.ready && now.signedIn)
      WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_check()));
    return widget.child;
  }
}

class _TermsSheet extends ConsumerWidget {
  const _TermsSheet({required this.items, required this.app});
  final List<Json> items;
  final String app;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s, c = context.sw;
    final updated = items.any((i) => i.str('reason') == 'updated');
    return Padding(
      key: const ValueKey('terms-sheet'),
      padding: EdgeInsets.fromLTRB(
        SwSpace.s5,
        SwSpace.s2,
        SwSpace.s5,
        SwSpace.s5 + MediaQuery.paddingOf(context).bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: c.accentSoft,
                shape: BoxShape.circle,
              ),
              child: Icon(Ic.info, size: 20, color: c.ink),
            ),
          ),
          const SizedBox(height: SwSpace.s4),
          Text(
            s(updated ? 'legal.updated.title' : 'legal.new.title'),
            style: context.type.displayS,
          ),
          const SizedBox(height: SwSpace.s2),
          Text(
            s(updated ? 'legal.updated.body' : 'legal.new.body'),
            style: context.type.bodyM.copyWith(color: c.muted),
          ),
          const SizedBox(height: SwSpace.s5),
          RowGroup(
            children: [
              for (final i in items)
                ProfileRow(
                  icon: i.str('slug') == 'privacy' ? Ic.shield : Ic.info,
                  label: i.str('title'),
                  trailing: Icon(Ic.externalLink, size: 16, color: c.subtle),
                  chevron: false,
                  onTap: () => openLegal(ref, i.str('slug')),
                ),
            ],
          ),
          const SizedBox(height: SwSpace.s5),
          SwButton(
            label: s('legal.agree'),
            large: true,
            expand: true,
            onPressed: () async {
              try {
                await ref.read(apiProvider).post<Json>('/me/legal', {
                  'app': app,
                  'documents': [for (final i in items) i.str('key')],
                });
              } on ApiException {
                // Not recorded (offline): the sheet comes back next start.
              }
              if (context.mounted) Navigator.pop(context);
            },
          ),
          const SizedBox(height: SwSpace.s2),
          SwButton(
            label: s('legal.later'),
            large: true,
            expand: true,
            variant: SwButtonVariant.ghost,
            onPressed: () => Navigator.pop(context),
          ),
        ],
      ),
    );
  }
}
