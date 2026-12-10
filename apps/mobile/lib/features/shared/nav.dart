import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:roj_flutter/core/api.dart';
import '../../state/providers.dart';
import 'package:roj_flutter/l10n/strings.dart';
import 'package:roj_flutter/ui/kit.dart';

export 'story_viewer.dart' show openStory, StoryViewer;

/// Card tap → prefetch the product (≤350ms, while the card shows the A loader) → open it.
/// The product page renders instantly when the prefetch won; otherwise it shows its skeleton.
Future<void> openProduct(BuildContext context, WidgetRef ref, Json product) async {
  final slug = product.str('slug');
  final prefetch = ref.read(productProvider(slug).future).then<void>((_) {}, onError: (_) {});
  await Future.any([prefetch, Future<void>.delayed(const Duration(milliseconds: 350))]);
  if (context.mounted) await context.push('/p/$slug');
}

/// Wishlist needs an account; guests are sent to sign in and come back.
Future<void> toggleWishlist(BuildContext context, WidgetRef ref, String productId) async {
  await requireSignIn(context, ref, () async {
    final was = ref.read(wishlistProvider).value?.contains(productId) ?? false;
    try {
      await ref.read(wishlistProvider.notifier).toggle(productId);
      if (context.mounted && !was) showSwToast(context, ref.s('wishlist.added'), icon: Ic.heart);
    } on ApiException catch (e) {
      if (context.mounted) showSwToast(context, e.message, error: true);
    }
  });
}

/// Gated action: guests sign in on pages pushed over this one (`return=1`) and come back to it explicitly
/// (`from`), then the action runs.
Future<void> requireSignIn(BuildContext context, WidgetRef ref, FutureOr<void> Function() action) async {
  if (ref.read(sessionProvider).signedIn) return action();
  HapticFeedback.selectionClick();
  await context.push(signInRoute(context));
  if (ref.read(sessionProvider).signedIn && context.mounted) await action();
}

/// `/welcome?return=1&from=<this page>` for sign-in started from the current page.
String signInRoute(BuildContext context) {
  final here = GoRouter.of(context).routerDelegate.currentConfiguration.uri.toString();
  return '/welcome?return=1&from=${Uri.encodeComponent(here)}';
}

/// Banner / story link → destination.
Future<void> openLink(BuildContext context, Json? link, {String? title}) async {
  if (link == null) return;
  final t = Uri.encodeComponent(title ?? '');
  switch (link.str('type')) {
    case 'collection':
      await context.push('/collection/${link.str('slug', link.str('id'))}?title=$t');
    case 'category':
      await context.push('/c/${link.str('slug', link.str('id'))}?title=$t');
    case 'product':
      await context.push('/p/${link.str('slug', link.str('id'))}');
    case 'brand':
      await context.push('/c/all?brand=${link.str('slug', link.str('id'))}&title=$t');
    case 'look':
      context.go('/discover?look=${link.str('id')}');
    default:
      // An in-app path (e.g. a promo link, /bag?promo=CODE) opens in place.
      final url = link.str('url');
      if (url.startsWith('/')) context.go(url);
  }
}

/// Category icon names come from the controlled set in catalog.taxonomy.CATEGORY_ICONS.
IconData categoryIconData(String? name) => switch (name) {
      'shirt' => Ic.shirt,
      'baby' => Ic.baby,
      'footprints' => Ic.footprints,
      'shopping-bag' => Ic.shoppingBag,
      'glasses' => Ic.glasses,
      'gem' => Ic.gem,
      'sparkles' => Ic.sparkles,
      'palette' => Ic.palette,
      'activity' => Ic.activity,
      'moon' => Ic.moon,
      'heart' => Ic.heart,
      'moon-star' => Ic.moonStar,
      'heart-handshake' => Ic.heartHandshake,
      'scissors' => Ic.scissors,
      'watch' => Ic.watch,
      'crown' => Ic.crown,
      'droplet' => Ic.droplet,
      'flower' => Ic.flower,
      'flower-2' => Ic.flower2,
      'wind' => Ic.wind,
      'sun' => Ic.sun,
      'brush' => Ic.brush,
      'spray-can' => Ic.sprayCan,
      'package' => Ic.package,
      'tag' => Ic.tag,
      'star' => Ic.star,
      'leaf' => Ic.leaf,
      'snowflake' => Ic.snowflake,
      'umbrella' => Ic.umbrella,
      'briefcase' => Ic.briefcase,
      'backpack' => Ic.backpack,
      'wallet' => Ic.wallet,
      'ribbon' => Ic.ribbon,
      _ => Ic.tag,
    };
