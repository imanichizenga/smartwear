import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/core/app_providers.dart';
import 'package:roj_flutter/design/theme.dart';
import 'package:roj_flutter/l10n/strings.dart';
import 'package:roj_flutter/ui/kit.dart';

/// "Deliveries now live in the Room Of Jeans Rider app" — where Rider Mode used to be (`/rider`, kept for old links
/// and pushes). Store buttons come from Admin → Settings → Rider app.
class GetRiderAppScreen extends ConsumerWidget {
  const GetRiderAppScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final c = context.sw;
    final cfg = ref.watch(configProvider).value?.obj('riderApp') ?? const <String, dynamic>{};
    // Same default as the server's RiderApp settings, so the button works before Admin fills them in.
    final play = (cfg['playStoreUrl'] as String?)?.trim().nonEmpty ?? 'https://play.google.com/store/apps/details?id=tz.co.roomofjeans.rider';
    final ios = ((cfg['appStoreUrl'] as String?) ?? '').trim();
    final onIos = !kIsWeb && Platform.isIOS;
    Future<void> open(String url) => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    final playButton = SwButton(
      key: const ValueKey('rider-app-play'),
      label: s('rapp.promo.play'),
      icon: Ic.download,
      variant: onIos ? SwButtonVariant.secondary : SwButtonVariant.premium,
      large: true,
      expand: true,
      onPressed: () => open(play),
    );
    final iosButton = ios.isEmpty
        ? Text(
            s('rapp.promo.soon'),
            style: context.type.caption.copyWith(color: c.muted),
            textAlign: TextAlign.center,
          )
        : SwButton(
            key: const ValueKey('rider-app-ios'),
            label: s('rapp.promo.ios'),
            icon: Ic.download,
            variant: onIos ? SwButtonVariant.premium : SwButtonVariant.secondary,
            large: true,
            expand: true,
            onPressed: () => open(ios),
          );
    return Scaffold(
      appBar: AppBar(
        leading: SwIconButton(icon: Ic.arrowLeft, semanticLabel: s('common.back'), onPressed: () => context.canPop() ? context.pop() : context.go('/profile')),
      ),
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(SwSpace.s6, SwSpace.s4, SwSpace.s6, SwSpace.s4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Reveal(
                      child: Container(
                        width: 112,
                        height: 112,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(26),
                          boxShadow: [BoxShadow(color: c.accent.withValues(alpha: 0.35), blurRadius: 36, spreadRadius: 2)],
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(26),
                          child: Image.asset('assets/rider/rider-app-icon.png', fit: BoxFit.cover, semanticLabel: s('rapp.name')),
                        ),
                      ),
                    ),
                    const SizedBox(height: SwSpace.s8),
                    Reveal(index: 1, child: Text(s('rapp.promo.title'), style: context.type.displayL)),
                    const SizedBox(height: SwSpace.s3),
                    Reveal(
                      index: 2,
                      child: Text(s('rapp.promo.body'), style: context.type.bodyM.copyWith(color: c.muted)),
                    ),
                    const SizedBox(height: SwSpace.s6),
                    for (final (i, (icon, k)) in const [
                      (Ic.package, 'rapp.promo.point1'),
                      (Ic.map, 'rapp.promo.point2'),
                      (Ic.wallet, 'rapp.promo.point3'),
                    ].indexed)
                      Reveal(
                        index: 3 + i,
                        child: Padding(
                          padding: const EdgeInsets.only(bottom: SwSpace.s3),
                          child: Row(
                            children: [
                              Container(
                                width: 36,
                                height: 36,
                                decoration: BoxDecoration(shape: BoxShape.circle, color: c.accentSoft),
                                child: Icon(icon, size: 16, color: c.accent),
                              ),
                              const SizedBox(width: SwSpace.s3),
                              Expanded(child: Text(s(k), style: context.type.bodyM)),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(SwSpace.s6, SwSpace.s2, SwSpace.s6, SwSpace.s4),
              child: Column(
                children: [
                  if (onIos) ...[iosButton, const SizedBox(height: SwSpace.s2), playButton] else ...[playButton, const SizedBox(height: SwSpace.s2), iosButton],
                  const SizedBox(height: SwSpace.s2),
                  SwButton(label: s('rapp.promo.back'), variant: SwButtonVariant.ghost, expand: true, onPressed: () => context.go('/')),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

extension on String {
  String? get nonEmpty => isEmpty ? null : this;
}
