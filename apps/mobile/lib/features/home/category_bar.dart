import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:roj_flutter/brand/a_loader.dart';
import 'package:roj_flutter/core/api.dart';
import '../../state/providers.dart';
import 'package:roj_flutter/design/theme.dart';
import 'package:roj_flutter/l10n/strings.dart';
import 'package:roj_flutter/ui/kit.dart';
import '../product/product_list_screen.dart' show categoryQuery;
import '../shared/nav.dart';

const _prefStyle = 'sw.categoryBarStyle';

/// Opens a category's product list: prefetch the first page (≤1.5 s, while the tapped control shows the gold
/// loader), then push. Returns once the route is on its way, so the control comes back to normal.
Future<void> openCategory(BuildContext context, WidgetRef ref, {required String slug, required String title, Map<String, String> params = const {}}) async {
  await prefetchCategory(ref, slug, params: params);
  if (!context.mounted) return;
  unawaited(context.push(categoryLocation(slug, title, params)));
}

/// The first page of a category's list, waited for ≤1.5 s (the header menu shows its loader meanwhile).
Future<void> prefetchCategory(WidgetRef ref, String slug, {Map<String, String> params = const {}}) async {
  try {
    await ref.read(productListProvider(categoryQuery(slug, params: params)).future).timeout(const Duration(milliseconds: 1500));
  } catch (_) {
    // Slow or offline: the list page shows its own skeleton / error.
  }
}

String categoryLocation(String slug, String title, [Map<String, String> params = const {}]) => Uri(path: '/c/$slug', queryParameters: {'title': title, ...params}).toString();

/// Style the inline category row was last shown in (`menu` = none), so the cold-start skeleton matches.
void rememberCategoryBarStyle(WidgetRef ref, String style) {
  final prefs = ref.read(prefsProvider);
  if (prefs.getString(_prefStyle) != style) prefs.setString(_prefStyle, style);
}

/// Home's compact category row, right under the header. `chips` (default): 36 dp rounded pills, "All" first;
/// `circles`: 52 dp photos with a caption. Categories with subcategories open the drawer at once (the tree is
/// in the payload); the others prefetch their products and open the list.
class CategoryBar extends ConsumerStatefulWidget {
  const CategoryBar({super.key, required this.section});
  final Json section;

  @override
  ConsumerState<CategoryBar> createState() => _CategoryBarState();
}

class _CategoryBarState extends ConsumerState<CategoryBar> {
  final _seen = <String>{}; // chips reveal once, never again on refresh or when scrolled back

  @override
  void initState() {
    super.initState();
    final style = widget.section.str('style', 'chips');
    final prefs = ref.read(prefsProvider);
    if (prefs.getString(_prefStyle) != style) prefs.setString(_prefStyle, style); // the next cold start's skeleton matches
  }

  List<String> get _quick => [
    for (final q in (widget.section['quickFilters'] as List?) ?? const ['new_in', 'best_sellers', 'sale']) '$q',
  ];

  Future<void> _open(Json c) async {
    if (c.flag('hasChildren')) {
      HapticFeedback.selectionClick();
      unawaited(showCategoryDrawer(context, ref, c, quickFilters: _quick));
      return;
    }
    await openCategory(context, ref, slug: c.str('slug'), title: c.str('name'));
  }

  /// "All": back to the top of Home when scrolled; otherwise nothing.
  void _all(ScrollPosition? home) {
    if (home == null || home.pixels <= 0) return;
    if (context.reduceMotion) {
      home.jumpTo(0);
    } else {
      home.animateTo(0, duration: SwMotion.slow, curve: SwMotion.atelier);
    }
  }

  Widget _reveal(String id, int i, Widget child) => Reveal(key: ValueKey(id), index: math.min(i, 6), stagger: 30, offset: 8, animate: _seen.add(id), child: child);

  @override
  Widget build(BuildContext context) {
    final s = ref.s;
    final items = widget.section.list('items');
    if (items.isEmpty) return const SizedBox.shrink();
    final home = Scrollable.maybeOf(context)?.position;
    final showAll = widget.section['showAll'] != false;
    final circles = widget.section.str('style') == 'circles';
    final entries = <Widget>[
      if (showAll && !circles) _reveal('_all', 0, CategoryChip(label: s('home.categories.all'), selected: true, onTap: () => _all(home))),
      for (final (i, c) in items.indexed)
        _reveal(
          c.str('id'),
          i + (showAll && !circles ? 1 : 0),
          circles
              ? _CircleItem(category: c, onTap: () => _open(c))
              : CategoryChip(
                  label: c.str('name'),
                  image: c.obj('image'),
                  icon: c.obj('image') == null && c.strN('icon') != null ? categoryIconData(c.strN('icon')) : null,
                  chevron: c.flag('hasChildren'),
                  semanticLabel: c.flag('hasChildren') ? s('category.subcategories', {'name': c.str('name')}) : c.str('name'),
                  onTap: () => _open(c),
                ),
        ),
    ];
    final scaler = MediaQuery.textScalerOf(context);
    final t = context.type;
    // Chips grow with the text (never clip) and stay one line: 36 dp at 1.0 → 52 dp section.
    final chipH = math.max(36.0, scaler.scale(t.titleS.fontSize! * (t.titleS.height ?? 1.4)) + SwSpace.s1_5 * 2 + 2);
    final rowH = circles ? 52 + SwSpace.s1_5 + scaler.scale(t.caption.fontSize! * (t.caption.height ?? 1.4)) + SwSpace.s2 * 2 : chipH + SwSpace.s2 * 2;
    final row = SizedBox(
      height: rowH,
      child: _EdgeFade(
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: SwSpace.s5, vertical: SwSpace.s2),
          itemCount: entries.length,
          separatorBuilder: (_, _) => SizedBox(width: circles ? SwSpace.s4 : SwSpace.s2),
          itemBuilder: (_, i) => Align(alignment: Alignment.topCenter, child: entries[i]),
        ),
      ),
    );
    if (!circles || widget.section['showLabel'] != true) return Semantics(container: true, label: s('home.categories'), child: row);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s3, SwSpace.s5, 0),
          child: Text(caps(s('home.categories')), style: t.labelS.copyWith(color: context.sw.muted)),
        ),
        row,
      ],
    );
  }
}

/// Soft 16 dp fade on the trailing edge so a horizontal row reads as scrollable (no scrollbar).
class _EdgeFade extends StatelessWidget {
  const _EdgeFade({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return LayoutBuilder(
      builder: (context, box) {
        final stop = box.maxWidth > 32 ? 1 - 16 / box.maxWidth : 0.5;
        return ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (r) => LinearGradient(
            begin: rtl ? Alignment.centerRight : Alignment.centerLeft,
            end: rtl ? Alignment.centerLeft : Alignment.centerRight,
            stops: [0, stop, 1],
            colors: const [Colors.white, Colors.white, Color(0x00FFFFFF)],
          ).createShader(r),
          child: ScrollConfiguration(behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false), child: child),
        );
      },
    );
  }
}

/// `circles` style: a 52 dp photo (no ring — rings belong to stories) or the icon on blush, caption below;
/// a tiny chevron badge when there is more inside (it becomes the loader while a list prefetches).
class _CircleItem extends StatefulWidget {
  const _CircleItem({required this.category, required this.onTap});
  final Json category;
  final Future<void> Function() onTap;
  @override
  State<_CircleItem> createState() => _CircleItemState();
}

class _CircleItemState extends State<_CircleItem> {
  bool _pending = false;

  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    final cat = widget.category;
    final more = cat.flag('hasChildren');
    final circle = SizedBox.square(
      dimension: 52,
      child: ClipOval(
        child: cat.obj('image') != null
            ? SwImage(cat.obj('image'), aspectRatio: 1, radius: 0)
            : ColoredBox(
                color: c.blush,
                child: Center(child: Icon(categoryIconData(cat.strN('icon')), size: 22, color: c.ink)),
              ),
      ),
    );
    return PressableLink(
      semanticLabel: cat.str('name'),
      loaderOverlay: false,
      onTap: () async {
        HapticFeedback.selectionClick();
        setState(() => _pending = true);
        try {
          await widget.onTap();
        } finally {
          if (mounted) setState(() => _pending = false);
        }
      },
      child: SizedBox(
        width: 64,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                circle,
                if (more || _pending)
                  PositionedDirectional(
                    end: -2,
                    bottom: -2,
                    child: Container(
                      width: 18,
                      height: 18,
                      decoration: BoxDecoration(
                        color: c.surface,
                        shape: BoxShape.circle,
                        border: Border.all(color: c.hairline),
                      ),
                      alignment: Alignment.center,
                      child: PendingSwap(
                        pending: _pending,
                        size: ALoaderSize.xs,
                        child: Icon(Ic.chevronDown, size: 10, color: c.muted),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: SwSpace.s1_5),
            Text(
              cat.str('name'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: context.type.caption.copyWith(color: c.ink),
            ),
          ],
        ),
      ),
    );
  }
}

/// Placeholder row shaped like the bar (pills or circles), so nothing moves when Home arrives.
class CategoryBarSkeleton extends ConsumerWidget {
  const CategoryBarSkeleton({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final style = ref.read(prefsProvider).getString(_prefStyle);
    // Menu (the default) has no inline row: the stories skeleton sits right under the header.
    if (style != 'chips' && style != 'circles') return const SizedBox.shrink();
    final circles = style == 'circles';
    const widths = [56.0, 84.0, 72.0, 96.0, 80.0, 88.0];
    return SizedBox(
      height: circles ? 84 : 52,
      child: ClipRect(
        child: OverflowBox(
          alignment: AlignmentDirectional.centerStart,
          maxWidth: double.infinity,
          child: Padding(
            padding: const EdgeInsetsDirectional.only(start: SwSpace.s5),
            child: Row(
              children: [
                for (final w in widths)
                  Padding(
                    padding: EdgeInsetsDirectional.only(end: circles ? SwSpace.s4 : SwSpace.s2),
                    child: circles
                        ? const Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Skeleton(width: 52, height: 52, radius: 26),
                              SizedBox(height: SwSpace.s2),
                              Skeleton(width: 44, height: 8),
                            ],
                          )
                        : Skeleton(width: w, height: 36, radius: SwRadius.full),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/* ------------------------------------------------------------------ the drawer */

/// Bottom drawer of a category's subcategories: 3-column grid, quick filters, "View all"; nested levels slide
/// in place (back chevron; Android back and a swipe go up a level first).
Future<void> showCategoryDrawer(BuildContext context, WidgetRef ref, Json category, {List<String> quickFilters = const ['new_in', 'best_sellers', 'sale']}) {
  return showSwSheet<void>(
    context,
    builder: (ctx) => _CategoryDrawer(root: category, quickFilters: quickFilters),
  );
}

class _CategoryDrawer extends ConsumerStatefulWidget {
  const _CategoryDrawer({required this.root, required this.quickFilters});
  final Json root;
  final List<String> quickFilters;
  @override
  ConsumerState<_CategoryDrawer> createState() => _CategoryDrawerState();
}

class _CategoryDrawerState extends ConsumerState<_CategoryDrawer> {
  late final List<Json> _path = [widget.root];
  bool _forward = true;
  bool _closing = false;

  /// × closes from any level (back and swipe go up first).
  void _close() {
    setState(() => _closing = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).pop();
    });
  }

  Json get _here => _path.last;

  void _down(Json c) {
    HapticFeedback.selectionClick();
    setState(() {
      _forward = true;
      _path.add(c);
    });
  }

  void _up() {
    if (_path.length == 1) return;
    setState(() {
      _forward = false;
      _path.removeLast();
    });
  }

  /// Prefetch → push the list over the drawer → then take the drawer away underneath, so the shopper never
  /// sees Home flash in between.
  Future<void> _go(String slug, String title, {Map<String, String> params = const {}}) async {
    final route = ModalRoute.of(context);
    final nav = Navigator.of(context);
    await openCategory(context, ref, slug: slug, title: title, params: params);
    await Future<void>.delayed(SwMotion.slow);
    if (route != null && route.isActive) nav.removeRoute(route);
  }

  static const _quick = {
    'new_in': ('category.quick.new_in', Ic.sparkles, {'isNew': '1', 'sort': 'newest'}),
    'best_sellers': ('category.quick.best_sellers', Ic.flame, {'sort': 'popular'}),
    'sale': ('category.quick.sale', Ic.tag, {'onSale': '1'}),
  };

  @override
  Widget build(BuildContext context) {
    final s = ref.s;
    final here = _here;
    final name = here.str('name');
    final reduce = context.reduceMotion;
    final level = KeyedSubtree(
      key: ValueKey(here.str('id')),
      child: _Level(category: here, icon: _path.reversed.map((c) => c.strN('icon')).nonNulls.firstOrNull, quickFilters: widget.quickFilters, quick: _quick, onOpen: _go, onDown: _down),
    );
    return PopScope(
      canPop: _path.length == 1 || _closing,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _up();
      },
      child: GestureDetector(
        // A firm swipe towards the start edge goes back up a level.
        onHorizontalDragEnd: _path.length > 1 ? (d) => (d.primaryVelocity ?? 0) > 400 ? _up() : null : null,
        child: Semantics(
          scopesRoute: true,
          namesRoute: true,
          explicitChildNodes: true,
          label: name,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(SwSpace.s2, SwSpace.s2, SwSpace.s2, 0),
                child: Row(
                  children: [
                    AnimatedSize(
                      duration: reduce ? Duration.zero : SwMotion.base,
                      curve: SwMotion.atelier,
                      child: _path.length > 1 ? SwIconButton(icon: Ic.chevronLeft, semanticLabel: s('common.back'), onPressed: _up) : const SizedBox(width: SwSpace.s3),
                    ),
                    Expanded(
                      child: AnimatedSwitcher(
                        duration: reduce ? SwMotion.fast : SwMotion.base,
                        layoutBuilder: (cur, prev) => Stack(alignment: AlignmentDirectional.centerStart, children: [...prev, ?cur]),
                        child: Semantics(
                          key: ValueKey(name),
                          header: true,
                          child: Text(name, style: context.type.displayS, maxLines: 1, overflow: TextOverflow.ellipsis),
                        ),
                      ),
                    ),
                    SwIconButton(icon: Ic.x, semanticLabel: s('common.close'), onPressed: _close),
                  ],
                ),
              ),
              Flexible(
                child: AnimatedSwitcher(
                  duration: reduce ? SwMotion.fast : SwMotion.base,
                  switchInCurve: SwMotion.atelier,
                  switchOutCurve: SwMotion.atelier,
                  layoutBuilder: (cur, prev) => Stack(alignment: Alignment.topCenter, children: [...prev, ?cur]),
                  transitionBuilder: (child, a) {
                    if (reduce) return FadeTransition(opacity: a, child: child);
                    // Shared axis: the new level comes in from the side we are heading to, the old one leaves the other way.
                    final incoming = child.key == ValueKey(here.str('id'));
                    final dx = (_forward ? 1 : -1) * (incoming ? 32.0 : -32.0);
                    return FadeTransition(
                      opacity: a,
                      child: AnimatedBuilder(
                        animation: a,
                        builder: (_, ch) => Transform.translate(offset: Offset(dx * (1 - a.value), 0), child: ch),
                        child: child,
                      ),
                    );
                  },
                  child: level,
                ),
              ),
              Padding(
                padding: EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s3, SwSpace.s5, SwSpace.s4 + MediaQuery.paddingOf(context).bottom),
                child: SwButton(key: ValueKey('all-${here.str('id')}'), label: s('category.viewAll', {'name': name}), large: true, expand: true, onPressed: () => _go(here.str('slug'), name)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Level extends ConsumerWidget {
  const _Level({required this.category, this.icon, required this.quickFilters, required this.quick, required this.onOpen, required this.onDown});
  final Json category;
  final String? icon; // nearest ancestor's icon, for children without their own
  final List<String> quickFilters;
  final Map<String, (String, IconData, Map<String, String>)> quick;
  final Future<void> Function(String slug, String title, {Map<String, String> params}) onOpen;
  final void Function(Json) onDown;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final kids = category.list('children');
    final name = category.str('name');
    final scaler = MediaQuery.textScalerOf(context);
    final caption = context.type.caption;
    return LayoutBuilder(
      builder: (context, box) {
        final tile = (box.maxWidth - SwSpace.s5 * 2 - SwSpace.s3 * 2) / 3;
        final extent = tile + SwSpace.s2 + scaler.scale(caption.fontSize! * (caption.height ?? 1.4)) + 2;
        return CustomScrollView(
          shrinkWrap: true,
          slivers: [
            if (quickFilters.isNotEmpty)
              SliverToBoxAdapter(
                child: SizedBox(
                  height: math.max(36.0, scaler.scale(20) + 14) + SwSpace.s3 * 2,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: SwSpace.s5, vertical: SwSpace.s3),
                    itemCount: quickFilters.where(quick.containsKey).length,
                    separatorBuilder: (_, _) => const SizedBox(width: SwSpace.s2),
                    itemBuilder: (_, i) {
                      final (label, icon, params) = quick[quickFilters.where(quick.containsKey).elementAt(i)]!;
                      return CategoryChip(
                        label: s(label),
                        icon: icon,
                        onTap: () => onOpen(category.str('slug'), '${s(label)} · $name', params: params),
                      );
                    },
                  ),
                ),
              ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s1, SwSpace.s5, SwSpace.s2),
              sliver: SliverGrid.builder(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 3, crossAxisSpacing: SwSpace.s3, mainAxisSpacing: SwSpace.s4, mainAxisExtent: extent),
                itemCount: kids.length,
                itemBuilder: (context, i) => Reveal(
                  key: ValueKey(kids[i].str('id')),
                  index: math.min(i, 9),
                  stagger: 20,
                  offset: 8,
                  child: _Tile(category: kids[i], icon: kids[i].strN('icon') ?? icon, size: tile, onTap: () => kids[i].flag('hasChildren') ? onDown(kids[i]) : onOpen(kids[i].str('slug'), kids[i].str('name'))),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Drawer tile: 1:1 rounded photo (blur-up from its thumbhash) or the icon on blush, name below.
class _Tile extends StatelessWidget {
  const _Tile({required this.category, this.icon, required this.size, required this.onTap});
  final Json category;
  final String? icon;
  final double size;
  final FutureOr<void> Function() onTap;
  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    final more = category.flag('hasChildren');
    return PressableLink(
      semanticLabel: category.str('name'),
      onTap: onTap,
      child: Column(
        children: [
          SizedBox.square(
            dimension: size,
            child: Stack(
              fit: StackFit.expand,
              children: [
                category.obj('image') != null
                    ? SwImage(category.obj('image'), aspectRatio: 1, radius: SwRadius.md)
                    : DecoratedBox(
                        decoration: BoxDecoration(color: c.blush, borderRadius: BorderRadius.circular(SwRadius.md)),
                        child: Center(child: Icon(categoryIconData(icon), size: 26, color: c.ink)),
                      ),
                if (more)
                  PositionedDirectional(
                    end: SwSpace.s1_5,
                    bottom: SwSpace.s1_5,
                    child: Container(
                      width: 20,
                      height: 20,
                      decoration: BoxDecoration(color: c.surface.withValues(alpha: 0.92), shape: BoxShape.circle),
                      alignment: Alignment.center,
                      child: Icon(Ic.chevronRight, size: 12, color: c.ink),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: SwSpace.s2),
          Text(
            category.str('name'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: context.type.caption.copyWith(color: c.ink, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }
}
