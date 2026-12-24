import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:roj_flutter/core/api.dart';
import '../../state/providers.dart';
import 'package:roj_flutter/design/theme.dart';
import 'package:roj_flutter/l10n/strings.dart';
import 'package:roj_flutter/ui/kit.dart';
import '../../ui/rail_hint.dart';
import '../../ui/social.dart';
import 'package:roj_flutter/ui/motion.dart';
import '../shared/nav.dart';
import 'categories_menu.dart';
import 'hero.dart';
import 'hero_film.dart';
import 'category_bar.dart';
import '../social/posts.dart' show PostsRailSection;
import 'package:roj_flutter/brand/animated_webp.dart';
import 'package:roj_flutter/brand/brand.dart';
import 'package:roj_flutter/brand/wordmark.dart';

/// Home is whatever the admin's Home Layout builder says, in order.
class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final home = ref.watch(homeProvider);
    return Scaffold(
      body: SwRefresh(
        edgeOffset: homeHeaderHeight,
        onRefresh: () => ref.refresh(homeProvider.future),
        child: CustomScrollView(
          slivers: [
            const _HomeHeader(),
            ...home.when(
              // Sections rise in, top to bottom, the first time Home builds (and as later ones scroll into view).
              data: (h) {
                final sections = h.list('sections');
                final bar = sections.where((s) => s.str('type') == 'category_bar').firstOrNull;
                rememberCategoryBarStyle(ref, bar?.str('style', 'menu') ?? 'none');
                // The same video can appear in Stories and the banner. Reuse its gallery still.
                final covers = <String, Json>{};
                for (final story in sections.where((s) => s.str('type') == 'stories').expand((s) => s.list('items'))) {
                  final cover = story.obj('cover');
                  if (cover == null || cover.str('type') != 'IMAGE') continue;
                  final video = story.list('items').map((i) => i.obj('media')).whereType<Json>().where((m) => m.str('type') == 'VIDEO').firstOrNull;
                  if (video != null && video.str('id').isNotEmpty) covers[video.str('id')] = cover;
                }
                return [
                for (final (i, s) in sections.indexed)
                  SliverToBoxAdapter(child: Reveal(key: ValueKey(s.str('id')), index: i.clamp(0, 4), offset: 18, child: HomeSection(section: s, covers: covers))),
                ];
              },
              loading: () => [const SliverToBoxAdapter(child: _HomeSkeleton())],
              error: (e, _) => [
                SliverFillRemaining(hasScrollBody: false, child: Center(child: LoadError(error: e, onRetry: () => ref.invalidate(homeProvider)))),
              ],
              skipLoadingOnRefresh: true,
              skipLoadingOnReload: true,
            ),
            SliverToBoxAdapter(child: SizedBox(height: SwSpace.s8 + context.bottomInset)),
          ],
        ),
      ),
    );
  }
}

class _HomeHeader extends ConsumerWidget {
  const _HomeHeader();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SliverAppBar(
      pinned: true,
      toolbarHeight: homeHeaderHeight,
      backgroundColor: context.sw.canvas.withValues(alpha: 0.94),
      // Logo + wordmark on the left; wishlist (with its count) and the categories menu (hanger) on the right.
      // Notifications live in Profile (the tab carries a dot while anything is unread).
      centerTitle: false,
      automaticallyImplyLeading: false,
      titleSpacing: SwSpace.s4,
      title: Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.center, children: [
        if (BrandScope.of(context).isRoj) ...[const _HeaderLogo(), const SizedBox(width: 10)],
        // Tighter tracking than elsewhere so the whole name fits beside the header actions; it scales down rather than clip.
        Flexible(child: BrandWordmark(style: context.type.titleS.copyWith(letterSpacing: 14 * 0.22, fontSize: 14, fontWeight: FontWeight.w700))),
      ]),
      actions: [
        const _WishlistButton(),
        const CategoriesMenuButton(key: ValueKey('categories-menu-button')),
        const SizedBox(width: SwSpace.s3),
      ],
    );
  }
}

/// The animated Room Of Jeans sticker (the intro's animation, looping), 32 dp; the still sticker under Reduce Motion.
class _HeaderLogo extends StatelessWidget {
  const _HeaderLogo();
  static const double _size = 32;

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final still = Image.asset(RojAssets.logoSmall, width: _size, height: _size, cacheWidth: (_size * dpr).round(), filterQuality: FilterQuality.medium, excludeFromSemantics: true);
    if (context.reduceMotion) return still;
    final need = _size * dpr;
    final file = RojAssets.stickers.entries.firstWhere((e) => e.key >= need, orElse: () => RojAssets.stickers.entries.last).value;
    return ExcludeSemantics(child: AnimatedWebp(source: WebpSource.asset(file), size: _size, placeholder: still));
  }
}

/// The wishlist heart with "Wishlist" under it (same style as the Categories label); the count badge stays on the icon.
class _WishlistButton extends ConsumerStatefulWidget {
  const _WishlistButton();
  @override
  ConsumerState<_WishlistButton> createState() => _WishlistButtonState();
}

class _WishlistButtonState extends ConsumerState<_WishlistButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    final count = ref.watch(wishlistProvider).value?.length ?? 0;
    final label = count > 0 ? '${ref.s('profile.wishlist')}, $count' : ref.s('profile.wishlist');
    final icon = Stack(alignment: Alignment.center, clipBehavior: Clip.none, children: [
      SizedBox.square(dimension: 28, child: Icon(Ic.heart, size: 22, color: c.ink)),
      Positioned(
        top: -3,
        right: -6,
        child: IgnorePointer(
          child: AnimatedScale(
            scale: count > 0 ? 1 : 0,
            duration: context.reduceMotion ? Duration.zero : SwMotion.base,
            curve: Curves.easeOutBack,
            child: Container(
              constraints: const BoxConstraints(minWidth: 16),
              height: 16,
              padding: const EdgeInsets.symmetric(horizontal: 4),
              alignment: Alignment.center,
              decoration: BoxDecoration(color: c.accent, borderRadius: BorderRadius.circular(8)),
              child: Text(count > 99 ? '99+' : '$count', style: context.type.caption.copyWith(fontSize: 10, height: 1, color: c.onAccent, fontWeight: FontWeight.w700)),
            ),
          ),
        ),
      ),
    ]);
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: GestureDetector(
        key: const ValueKey('wishlist-button'),
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: () => requireSignIn(context, ref, () => context.push('/wishlist')),
        child: HeaderAction(icon: icon, label: ref.s('header.wishlist'), labelKey: const ValueKey('wishlist-label'), pressed: _pressed),
      ),
    );
  }
}

class HomeSection extends ConsumerWidget {
  const HomeSection({super.key, required this.section, this.covers = const {}});
  final Json section;
  final Map<String, Json> covers;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = section;
    final title = s.strN('title');
    return switch (s.str('type')) {
      // Menu (default): the categories live in the header's hanger menu; chips / circles bring the row back.
      'category_bar' => s.str('style', 'menu') == 'menu' ? const SizedBox.shrink() : CategoryBar(section: s),
      'stories' => _Stories(items: s.list('items')),
      'hero' => HomeHero(covers: covers, items: s.list('items'), autoAdvance: Duration(milliseconds: s.integer('autoAdvanceMs', 5500))),
      'new_in' || 'product_rail' || 'recently_viewed' => s.list('items').isEmpty
          ? const SizedBox.shrink()
          : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SectionHeader(title ?? ref.s('home.newIn'), onViewAll: () => context.push('/c/all?title=${Uri.encodeComponent(title ?? '')}')),
              ProductRail(items: s.list('items')),
            ]),
      'collections' => _Collections(title: title ?? ref.s('home.collections'), items: s.list('items')),
      'drop_countdown' => s.obj('drop') == null ? const SizedBox.shrink() : _DropCountdown(drop: s.obj('drop')!),
      'category_tiles' => _CategoryTiles(title: title, items: s.list('items')),
      'for_you' => _ForYou(title: title ?? ref.s('home.forYou'), items: s.list('items')),
      'brand_spotlight' => s.obj('brand') == null ? const SizedBox.shrink() : _BrandSpotlight(brand: s.obj('brand')!, items: s.list('items'), title: title),
      'beauty_corner' => _BeautyCorner(title: title ?? ref.s('home.beautyCorner'), categories: s.list('categories'), items: s.list('items')),
      'looks_teaser' => _LooksTeaser(title: title, items: s.list('items')),
      'posts' => PostsRailSection(section: s),
      'banner' => s.list('items').isEmpty ? const SizedBox.shrink() : HomeHero(covers: covers, items: s.list('items').take(1).toList(), autoAdvance: Duration.zero),
      _ => const SizedBox.shrink(),
    };
  }
}

/* ------------------------------------------------------------------ stories */
class _Stories extends ConsumerWidget {
  const _Stories({required this.items});
  final List<Json> items;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (items.isEmpty) return const SizedBox.shrink();
    final c = context.sw;
    return SizedBox(
      height: 112,
      child: RailScrollHint(
        arrowTop: 46,
        builder: (context, controller) => ListView.separated(
          controller: controller,
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s3, SwSpace.s5, 0),
          itemCount: items.length,
          separatorBuilder: (_, _) => const SizedBox(width: SwSpace.s4),
          itemBuilder: (context, i) {
            final st = items[i];
            final seen = st.flag('seen');
            final source = sourceOf(st);
            final label = storyLabel(ref.s, st);
            final ring = source == SocialSource.editorial
                // Editorial bubbles keep today's look exactly.
                ? Container(
                    width: 68,
                    height: 68,
                    padding: const EdgeInsets.all(2.5),
                    decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: seen ? c.hairline : c.accent, width: 1.5)),
                    child: ClipOval(child: SwImage(st.obj('cover'), aspectRatio: 1, radius: 0)),
                  )
                : SizedBox.square(
                    dimension: 68,
                    child: Stack(clipBehavior: Clip.none, children: [
                      Positioned.fill(child: SourceRing(source: source, seen: seen, child: ClipOval(child: SwImage(st.obj('cover'), aspectRatio: 1, radius: 0)))),
                      Positioned(right: -1, bottom: -1, child: SourceBadge(source)),
                    ]),
                  );
            return PressableLink(
              key: ValueKey('story-${st.str('id')}'),
              semanticLabel: source == SocialSource.editorial ? label : ref.s('social.storyFrom', {'name': label}),
              loaderOverlay: false,
              onTap: () => openStory(context, items, i),
              child: SizedBox(
                width: 68,
                child: Column(children: [
                  Bump(value: st.list('items').length, scale: 0.12, child: ring),
                  const SizedBox(height: SwSpace.s2),
                  Text(label, style: context.type.caption.copyWith(color: c.ink), maxLines: 1, overflow: TextOverflow.ellipsis),
                ]),
              ),
            );
          },
        ),
      ),
    );
  }
}

/* ------------------------------------------------------------------ rails & grids */
class ProductRail extends ConsumerWidget {
  const ProductRail({super.key, required this.items, this.cardWidth = 156, this.onSelect});
  final List<Json> items;
  final double cardWidth;
  final ValueChanged<Json>? onSelect;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final wish = ref.watch(wishlistProvider).value ?? const <String>{};
    return SizedBox(
      height: productCardExtent(context, cardWidth),
      // Chevrons centred on the photos (and a fading edge) say there is more to swipe.
      child: RailScrollHint(
        arrowTop: cardWidth * 5 / 8,
        builder: (context, controller) => ListView.separated(
          controller: controller,
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: SwSpace.s5),
          itemCount: items.length,
          separatorBuilder: (_, _) => const SizedBox(width: SwSpace.s4),
          itemBuilder: (context, i) => ProductCard(
            product: items[i],
            width: cardWidth,
            wishlisted: wish.contains(items[i].str('id')),
            onTap: onSelect == null ? () => openProduct(context, ref, items[i]) : () => onSelect!(items[i]),
            onWishlist: () => toggleWishlist(context, ref, items[i].str('id')),
          ),
        ),
      ),
    );
  }
}

class ProductGrid extends ConsumerWidget {
  const ProductGrid({super.key, required this.items, this.padding = const EdgeInsets.symmetric(horizontal: SwSpace.s5)});
  final List<Json> items;
  final EdgeInsets padding;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final wish = ref.watch(wishlistProvider).value ?? const <String>{};
    return Padding(
      padding: padding,
      child: LayoutBuilder(builder: (context, box) {
        final w = (box.maxWidth - SwSpace.s4) / 2;
        return Wrap(spacing: SwSpace.s4, runSpacing: SwSpace.s8, children: [
          for (final p in items)
            ProductCard(product: p, width: w, wishlisted: wish.contains(p.str('id')), onTap: () => openProduct(context, ref, p), onWishlist: () => toggleWishlist(context, ref, p.str('id'))),
        ]);
      }),
    );
  }
}

class _ForYou extends StatelessWidget {
  const _ForYou({required this.title, required this.items});
  final String title;
  final List<Json> items;
  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [SectionHeader(title), ProductGrid(items: items.take(8).toList())]);
  }
}

/* ------------------------------------------------------------------ collections */
class _Collections extends StatelessWidget {
  const _Collections({required this.title, required this.items});
  final String title;
  final List<Json> items;
  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SectionHeader(title),
      SizedBox(
        height: 240 * 5 / 4 + 112 * MediaQuery.textScalerOf(context).scale(1),
        child: RailScrollHint(
          arrowTop: 240 * 5 / 8,
          builder: (context, controller) => ListView.separated(
          controller: controller,
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: SwSpace.s5),
          itemCount: items.length,
          separatorBuilder: (_, _) => const SizedBox(width: SwSpace.s4),
          itemBuilder: (context, i) {
            final c = items[i];
            return SizedBox(
              width: 240,
              child: PressableLink(
                semanticLabel: c.str('title'),
                onTap: () => context.push('/collection/${c.str('slug')}?title=${Uri.encodeComponent(c.str('title'))}'),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SwImage(c.obj('cover')),
                  const SizedBox(height: SwSpace.s3),
                  Text(c.str('title'), style: context.type.displayS),
                  const SizedBox(height: SwSpace.s1),
                  Text(c.str('subtitle'), style: context.type.bodyS.copyWith(color: context.sw.muted), maxLines: 2, overflow: TextOverflow.ellipsis),
                ]),
              ),
            );
          },
        ),
        ),
      ),
    ]);
  }
}

/* ------------------------------------------------------------------ drop countdown (real data only) */
class _DropCountdown extends ConsumerStatefulWidget {
  const _DropCountdown({required this.drop});
  final Json drop;
  @override
  ConsumerState<_DropCountdown> createState() => _DropCountdownState();
}

class _DropCountdownState extends ConsumerState<_DropCountdown> {
  Timer? _t;
  late bool _subscribed = widget.drop.flag('subscribed');

  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final launches = DateTime.tryParse(widget.drop.str('launchesAt'));
    if (launches == null) return const SizedBox.shrink();
    final left = launches.difference(DateTime.now());
    if (left.isNegative) return const SizedBox.shrink();
    const on = SwColors.dark;
    final parts = [(left.inDays, 'D'), (left.inHours % 24, 'H'), (left.inMinutes % 60, 'M'), (left.inSeconds % 60, 'S')];
    return Padding(
      padding: const EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s10, SwSpace.s5, 0),
      child: Sheen(
        borderRadius: SwRadius.md,
        delay: const Duration(milliseconds: 900),
        child: ColoredBox(
          color: on.canvas,
          child: SizedBox(height: 232, child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            SizedBox(width: 128, child: SwImage(widget.drop.obj('cover'), aspectRatio: null, radius: 0)),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(SwSpace.s5),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(caps(ref.s('home.dropIn')), style: context.type.labelS.copyWith(color: on.accent)),
                  const SizedBox(height: SwSpace.s2),
                  Text(widget.drop.str('title'), style: context.type.displayS.copyWith(color: on.ink)),
                  const SizedBox(height: SwSpace.s4),
                  Row(children: [
                    for (final (v, u) in parts) ...[
                      // Each unit rolls to its next value like a departures board.
                      ClipRect(child: RollingText(v.toString().padLeft(2, '0'), style: context.type.priceM.copyWith(color: on.ink, fontFeatures: const [FontFeature.tabularFigures()]))),
                      Padding(padding: const EdgeInsets.only(left: 2, right: SwSpace.s3, top: 4), child: Text(u, style: context.type.caption.copyWith(color: on.muted))),
                    ],
                  ]),
                  const SizedBox(height: SwSpace.s4),
                  SwButton(
                    label: _subscribed ? ref.s('home.notifyOn') : ref.s('home.notifyMe'),
                    icon: _subscribed ? Ic.bookmarkCheck : Ic.bell,
                    variant: SwButtonVariant.premium,
                    onPressed: _subscribed
                        ? null
                        : () => requireSignIn(context, ref, () async {
                              await ref.read(apiProvider).post<Json>('/collections/${widget.drop.str('id')}/notify');
                              HapticFeedback.lightImpact();
                              if (mounted) setState(() => _subscribed = true);
                            }),
                  ),
                ]),
              ),
            ),
          ])),
        ),
      ),
    );
  }
}

/* ------------------------------------------------------------------ categories */
class _CategoryTiles extends ConsumerWidget {
  const _CategoryTiles({required this.title, required this.items});
  final String? title;
  final List<Json> items;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (items.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SectionHeader(title ?? ref.s('home.collections')),
      SizedBox(
        height: 132,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: SwSpace.s5),
          itemCount: items.length,
          separatorBuilder: (_, _) => const SizedBox(width: SwSpace.s3),
          itemBuilder: (context, i) => CategoryTile(category: items[i]),
        ),
      ),
    ]);
  }
}

/// Category tile: the category photo when the admin set one, otherwise its thin icon on blush.
class CategoryTile extends StatelessWidget {
  const CategoryTile({super.key, required this.category, this.size = 96});
  final Json category;
  final double size;
  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    return SizedBox(
      width: size,
      child: PressableLink(
        semanticLabel: category.str('name'),
        onTap: () => context.push('/c/${category.str('slug')}?title=${Uri.encodeComponent(category.str('name'))}'),
        child: Column(children: [
          SizedBox.square(
            dimension: size,
            child: category.obj('image') != null
                ? SwImage(category.obj('image'), aspectRatio: 1, radius: SwRadius.md)
                : DecoratedBox(
                    decoration: BoxDecoration(color: c.blush, borderRadius: BorderRadius.circular(SwRadius.md)),
                    child: Center(child: Icon(categoryIconData(category.strN('icon')), size: 28, color: c.ink)),
                  ),
          ),
          const SizedBox(height: SwSpace.s2),
          Text(category.str('name'), style: context.type.caption.copyWith(color: c.ink, fontWeight: FontWeight.w600), textAlign: TextAlign.center, maxLines: 1, overflow: TextOverflow.ellipsis),
        ]),
      ),
    );
  }
}

/* ------------------------------------------------------------------ brand spotlight */
class _BrandSpotlight extends StatelessWidget {
  const _BrandSpotlight({required this.brand, required this.items, this.title});
  final Json brand;
  final List<Json> items;
  final String? title;
  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SectionHeader(title ?? brand.str('name')),
      Padding(padding: const EdgeInsets.symmetric(horizontal: SwSpace.s5), child: SwImage(brand.obj('cover'), aspectRatio: 16 / 10)),
      Padding(
        padding: const EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s4, SwSpace.s5, SwSpace.s5),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(brand.str('name'), style: context.type.displayS),
          const SizedBox(height: SwSpace.s2),
          Text(brand.str('story'), style: context.type.bodyS.copyWith(color: context.sw.muted), maxLines: 3, overflow: TextOverflow.ellipsis),
        ]),
      ),
      if (items.isNotEmpty) ProductRail(items: items, cardWidth: 140),
    ]);
  }
}

/* ------------------------------------------------------------------ beauty corner */
class _BeautyCorner extends StatelessWidget {
  const _BeautyCorner({required this.title, required this.categories, required this.items});
  final String title;
  final List<Json> categories, items;
  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.only(top: SwSpace.s10),
      color: context.sw.blush,
      padding: const EdgeInsets.only(bottom: SwSpace.s8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SectionHeader(title, padding: const EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s8, SwSpace.s5, SwSpace.s4)),
        if (categories.isNotEmpty)
          SizedBox(
            height: 44,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: SwSpace.s5),
              itemCount: categories.length,
              separatorBuilder: (_, _) => const SizedBox(width: SwSpace.s2),
              itemBuilder: (context, i) {
                final c = categories[i];
                return ChoiceChipSw(
                  label: c.str('name'),
                  selected: false,
                  leading: Icon(categoryIconData(c.strN('icon')), size: 16, color: context.sw.ink),
                  onTap: () => context.push('/c/${c.str('slug')}?title=${Uri.encodeComponent(c.str('name'))}'),
                );
              },
            ),
          ),
        const SizedBox(height: SwSpace.s5),
        ProductRail(items: items),
      ]),
    );
  }
}

/* ------------------------------------------------------------------ looks teaser */
class _LooksTeaser extends ConsumerStatefulWidget {
  const _LooksTeaser({required this.items, this.title});
  final List<Json> items;
  final String? title;
  @override
  ConsumerState<_LooksTeaser> createState() => _LooksTeaserState();
}

// Only preview the leading visible card. Opening a story or switching tabs
// stops the preview, even when the tab is retained in the navigation shell.
class _LooksTeaserState extends ConsumerState<_LooksTeaser> {
  final _playing = ValueNotifier(false);
  ScrollPosition? _parent;
  int _index = 0;
  late final AppLifecycleListener _life = AppLifecycleListener(onStateChange: (_) => _visibility());

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _life;
    final parent = Scrollable.maybeOf(context)?.position;
    if (parent != _parent) {
      _parent?.removeListener(_visibility);
      _parent = parent?..addListener(_visibility);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _visibility());
  }

  void _visibility() {
    if (!mounted) return;
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.attached || !box.hasSize) return;
    final y = box.localToGlobal(Offset.zero).dy + box.size.height - 130;
    _playing.value = y > 60 && y < MediaQuery.sizeOf(context).height - 100 &&
        TickerMode.valuesOf(context).enabled && (ModalRoute.isCurrentOf(context) ?? true) &&
        !context.reduceMotion && WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  }

  @override
  void dispose() {
    _life.dispose();
    _parent?.removeListener(_visibility);
    _playing.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    final title = widget.title;
    if (items.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SectionHeader(title ?? ref.s('looks.shopThisLook'), onViewAll: () => context.go('/discover')),
      SizedBox(
        height: 260,
        child: NotificationListener<ScrollUpdateNotification>(
          onNotification: (event) {
            final first = (event.metrics.pixels / (146 + SwSpace.s3)).round().clamp(0, items.length - 1);
            if (first != _index) setState(() => _index = first);
            return false;
          },
          child: RailScrollHint(
            builder: (context, controller) => ListView.separated(
              controller: controller,
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: SwSpace.s5),
              itemCount: items.length,
              separatorBuilder: (_, _) => const SizedBox(width: SwSpace.s3),
              itemBuilder: (context, i) {
                final media = items[i].obj('media');
                final preview = media?.str('previewUrl') ?? '';
                return SizedBox(
                  width: 146,
                  child: PressableLink(
                    semanticLabel: items[i].str('caption'),
                    onTap: () => context.go('/discover?look=${items[i].str('id')}'),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(SwRadius.xs),
                      child: Stack(fit: StackFit.expand, children: [
                        if (media != null && preview.isNotEmpty && i == _index)
                          HeroFilm(media: {...media, 'url': preview}, photo: null, playing: _playing, selected: true)
                        else
                          SwImage(media, aspectRatio: 9 / 16),
                        Positioned(left: SwSpace.s3, bottom: SwSpace.s3, child: Icon(Ic.play, size: 16, color: SwColors.dark.ink)),
                      ]),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    ]);
  }
}

/* ------------------------------------------------------------------ skeleton */
class _HomeSkeleton extends StatelessWidget {
  const _HomeSkeleton();
  @override
  Widget build(BuildContext context) {
    // Same rhythm as the real top of Home: category bar (only if it was last shown inline), stories, hero.
    return SkeletonLoading(top: 260, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const CategoryBarSkeleton(),
      Padding(
        padding: const EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s3, SwSpace.s5, SwSpace.s5),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(height: 92, child: ClipRect(child: OverflowBox(alignment: Alignment.centerLeft, maxWidth: double.infinity, child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [for (var i = 0; i < 6; i++) const Padding(padding: EdgeInsets.only(right: SwSpace.s4), child: Column(children: [Skeleton(width: 68, height: 68, radius: 34), SizedBox(height: SwSpace.s2), Skeleton(width: 44, height: 8)]))])))),
          const SizedBox(height: SwSpace.s6),
          const Skeleton(aspectRatio: 4 / 5),
          const SizedBox(height: SwSpace.s8),
          const Skeleton(width: 160, height: 24),
          const SizedBox(height: SwSpace.s4),
          Row(children: const [Expanded(child: Skeleton(aspectRatio: 4 / 5)), SizedBox(width: SwSpace.s4), Expanded(child: Skeleton(aspectRatio: 4 / 5))]),
        ]),
      ),
    ]));
  }
}
