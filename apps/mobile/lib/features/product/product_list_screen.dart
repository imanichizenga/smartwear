import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:roj_flutter/brand/a_loader.dart';
import 'package:roj_flutter/core/api.dart';
import '../../state/providers.dart';
import 'package:roj_flutter/design/theme.dart';
import 'package:roj_flutter/l10n/strings.dart';
import 'package:roj_flutter/ui/kit.dart';
import 'package:roj_flutter/ui/motion.dart';
import '../shared/nav.dart';

/// The list query for a category (or `all`) and its route params — shared by the page and by every control that
/// prefetches it before pushing, so the page opens on a warm cache.
ProductQuery categoryQuery(String? category, {String? collection, Map<String, String> params = const {}}) => ProductQuery(
      category: category == 'all' ? null : category,
      collection: collection,
      sort: params['sort'],
      brand: params['brand'],
      filters: {for (final k in const ['isNew', 'onSale', 'badge']) if (params[k]?.isNotEmpty == true) k: [params[k]!]},
    );

/// 2-column 4:5 grid with infinite scroll; used for categories, collections, brands and search. A category with
/// subcategories gets a chips row under the app bar ("All" first); a chip swaps the grid in place.
class ProductListScreen extends ConsumerStatefulWidget {
  const ProductListScreen({super.key, this.category, this.collection, this.title, this.params = const {}});
  final String? category, collection, title;

  /// Route query params: sort, isNew, onSale, badge, brand (quick filters from the category drawer).
  final Map<String, String> params;

  @override
  ConsumerState<ProductListScreen> createState() => _ProductListScreenState();
}

class _ProductListScreenState extends ConsumerState<ProductListScreen> {
  String? _sub; // selected subcategory slug; null = the whole category

  @override
  Widget build(BuildContext context) {
    final cat = widget.category;
    final hasCat = cat != null && cat != 'all';
    final children = hasCat ? (ref.watch(subcategoriesProvider(cat)).value ?? const <Json>[]) : const <Json>[];
    final q = categoryQuery(_sub ?? cat, collection: widget.collection, params: widget.params);
    final chipsH = math.max(36.0, MediaQuery.textScalerOf(context).scale(20) + 14) + SwSpace.s2 * 2;
    return Scaffold(
      appBar: AppBar(
        leading: SwIconButton(icon: Ic.arrowLeft, semanticLabel: ref.s('common.back'), onPressed: () => context.pop()),
        title: Text(widget.title?.isNotEmpty == true ? widget.title! : ref.s('home.newIn'), style: context.type.displayS),
        bottom: children.isEmpty
            ? null
            : PreferredSize(
                preferredSize: Size.fromHeight(chipsH),
                child: SizedBox(
                  height: chipsH,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: SwSpace.s5, vertical: SwSpace.s2),
                    itemCount: children.length + 1,
                    separatorBuilder: (_, _) => const SizedBox(width: SwSpace.s2),
                    itemBuilder: (_, i) {
                      final slug = i == 0 ? null : children[i - 1].str('slug');
                      return ChoiceChipSw(
                        dense: true,
                        label: i == 0 ? ref.s('home.categories.all') : children[i - 1].str('name'),
                        selected: _sub == slug,
                        onTap: () => setState(() => _sub = slug),
                      );
                    },
                  ),
                ),
              ),
      ),
      // A chip swaps the grid in place with a cross-fade.
      body: AnimatedSwitcher(
        duration: context.reduceMotion ? Duration.zero : SwMotion.base,
        switchInCurve: SwMotion.atelier,
        child: ProductGridView(key: ValueKey(q), query: q),
      ),
    );
  }
}

class ProductGridView extends ConsumerWidget {
  const ProductGridView({super.key, required this.query, this.header});
  final ProductQuery query;
  final Widget? header;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final page = ref.watch(productListProvider(query));
    final wish = ref.watch(wishlistProvider).value ?? const <String>{};
    return page.when(
      skipLoadingOnRefresh: true,
      skipLoadingOnReload: true,
      loading: () => CustomScrollView(physics: const NeverScrollableScrollPhysics(), slivers: [if (header != null) SliverToBoxAdapter(child: header), const SliverToBoxAdapter(child: GridSkeleton())]),
      error: (e, _) => CustomScrollView(slivers: [
        if (header != null) SliverToBoxAdapter(child: header),
        SliverFillRemaining(hasScrollBody: false, child: Center(child: LoadError(error: e, onRetry: () => ref.invalidate(productListProvider(query))))),
      ]),
      data: (pg) => NotificationListener<ScrollNotification>(
        onNotification: (n) {
          if (n.metrics.extentAfter < 600) ref.read(productListProvider(query).notifier).loadMore();
          return false;
        },
        child: SwRefresh(
        onRefresh: () => ref.refresh(productListProvider(query).future),
        child: CustomScrollView(physics: const AlwaysScrollableScrollPhysics(), slivers: [
          if (header != null) SliverToBoxAdapter(child: header),
          if (pg.items.isEmpty)
            SliverFillRemaining(hasScrollBody: false, child: EmptyState(title: ref.s('search.noResults.title'), body: ref.s('search.noResults.body'), icon: Ic.search))
          else
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s4, SwSpace.s5, 0),
              sliver: SliverGrid.builder(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 2,
                  mainAxisSpacing: SwSpace.s6,
                  crossAxisSpacing: SwSpace.s4,
                  mainAxisExtent: productCardExtent(context, (MediaQuery.sizeOf(context).width - SwSpace.s5 * 2 - SwSpace.s4) / 2),
                ),
                itemCount: pg.items.length,
                // Cards rise in as they scroll into view, in pairs (left then right) so rows feel composed.
                itemBuilder: (context, i) => Reveal(
                  key: ValueKey(pg.items[i].str('id')),
                  index: i < 6 ? i : i % 2,
                  child: ProductCard(
                    product: pg.items[i],
                    hero: true,
                    wishlisted: wish.contains(pg.items[i].str('id')),
                    onTap: () => openProduct(context, ref, pg.items[i]),
                    onWishlist: () => toggleWishlist(context, ref, pg.items[i].str('id')),
                  ),
                ),
              ),
            ),
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(0, SwSpace.s8, 0, SwSpace.s8 + context.bottomInset),
              child: Center(
                child: pg.loadingMore
                    ? const ALoader(size: ALoaderSize.lg)
                    : pg.loadMoreFailed
                        ? SwButton(label: ref.s('common.retry'), icon: Ic.refreshCw, variant: SwButtonVariant.ghost, onPressed: () => ref.read(productListProvider(query).notifier).loadMore(retry: true))
                        : const SizedBox.shrink(),
              ),
            ),
          ),
        ]),
        ),
      ),
    );
  }
}

class GridSkeleton extends StatelessWidget {
  const GridSkeleton({super.key});
  @override
  Widget build(BuildContext context) {
    Widget card() => const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Skeleton(aspectRatio: 4 / 5), SizedBox(height: SwSpace.s3), Skeleton(width: 60, height: 10), SizedBox(height: SwSpace.s2), Skeleton(width: 120, height: 12), SizedBox(height: SwSpace.s2), Skeleton(width: 70, height: 14)]);
    return Padding(
      padding: const EdgeInsets.all(SwSpace.s5),
      child: Column(children: [
        for (var r = 0; r < 2; r++) ...[
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Expanded(child: card()), const SizedBox(width: SwSpace.s4), Expanded(child: card())]),
          const SizedBox(height: SwSpace.s8),
        ],
      ]),
    );
  }
}
