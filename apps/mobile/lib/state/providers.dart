// Customer-app state: catalog, cart, wishlist, orders, loyalty. Shared providers (prefs, theme, online, config,
// session, api) live in package:roj_flutter and are re-exported here so screens import one file.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/core/app_providers.dart';

export 'package:roj_flutter/core/app_providers.dart';

/* ------------------------------------------------------------------ catalog */

final homeProvider = FutureProvider<Json>((ref) {
  ref.watch(sessionProvider.select((s) => s.user?['id']));
  return ref.read(apiProvider).get<Json>('/home');
});

final categoriesProvider = FutureProvider<List<Json>>((ref) async {
  final r = await ref.read(apiProvider).get<Json>('/categories');
  return r.list('items');
});

/// A category's subcategories for the list page's chips, from the cached nav tree: empty ones hidden, and
/// single-child pass-through levels skipped (Women → Clothing → Dresses… shows Dresses, Tops…).
final subcategoriesProvider = FutureProvider.family<List<Json>, String>((ref, slug) async {
  Json? find(List<Json> xs) {
    for (final x in xs) {
      if (x.str('slug') == slug) return x;
      final hit = find(x.list('children'));
      if (hit != null) return hit;
    }
    return null;
  }

  List<Json> live(Json n) => [for (final c in n.list('children')) if (c.integer('productCount') > 0) c];
  final node = find(await ref.watch(categoriesProvider.future));
  if (node == null) return const [];
  var kids = live(node);
  while (kids.length == 1 && live(kids.first).isNotEmpty) {
    kids = live(kids.first);
  }
  return kids;
});

/// Bottom-tab taps, so a tab can react to being opened or re-tapped (Search focuses; a second tap clears).
class TabEvent {
  const TabEvent(this.index, {this.reselect = false, this.seq = 0});
  final int index;
  final bool reselect;
  final int seq;
}

final tabEventsProvider = NotifierProvider<TabEvents, TabEvent?>(TabEvents.new);

class TabEvents extends Notifier<TabEvent?> {
  @override
  TabEvent? build() => null;
  void tap(int index, {required bool reselect}) => state = TabEvent(index, reselect: reselect, seq: (state?.seq ?? 0) + 1);
}

final looksProvider = FutureProvider<List<Json>>((ref) async => (await ref.read(apiProvider).get<Json>('/looks')).list('items'));

final productProvider = FutureProvider.family<Json, String>((ref, slug) => ref.read(apiProvider).get<Json>('/products/$slug'));

/// Query for product lists & search (category, q, filters, sort).
class ProductQuery {
  const ProductQuery({this.category, this.q, this.sort, this.filters = const {}, this.collection, this.brand});
  final String? category, q, sort, collection, brand;
  final Map<String, List<String>> filters;

  Map<String, dynamic> toQuery(String? cursor) => {
        'category': category,
        'q': q,
        'sort': sort,
        'collection': collection,
        'brand': brand,
        'cursor': cursor,
        'limit': 20,
        for (final e in filters.entries) e.key: e.value.join(','),
      };

  ProductQuery copyWith({String? q, String? sort, Map<String, List<String>>? filters}) =>
      ProductQuery(category: category, q: q ?? this.q, sort: sort ?? this.sort, filters: filters ?? this.filters, collection: collection, brand: brand);

  @override
  bool operator ==(Object o) => o is ProductQuery && o.category == category && o.q == q && o.sort == sort && o.collection == collection && o.brand == brand && jsonEncode(o.filters) == jsonEncode(filters);
  @override
  int get hashCode => Object.hash(category, q, sort, collection, brand, jsonEncode(filters));
}

class ProductPage {
  const ProductPage({this.items = const [], this.nextCursor, this.loadingMore = false, this.loadMoreFailed = false, this.total, this.facets});
  final List<Json> items;
  final String? nextCursor;
  final bool loadingMore;

  /// The last "next page" request failed (offline): the grid offers a retry instead of spinning forever.
  final bool loadMoreFailed;
  final int? total;
  final Json? facets;
}

final productListProvider = AsyncNotifierProvider.family<ProductListNotifier, ProductPage, ProductQuery>(ProductListNotifier.new);

class ProductListNotifier extends AsyncNotifier<ProductPage> {
  ProductListNotifier(this.query);
  final ProductQuery query;

  @override
  Future<ProductPage> build() async {
    final r = await ref.read(apiProvider).get<Json>('/products', query: query.toQuery(null));
    return ProductPage(items: r.list('items'), nextCursor: r.strN('nextCursor'), total: r.intN('total'), facets: r.obj('facets'));
  }

  /// Infinite scroll: append the next cursor page. After a failure only an explicit [retry] tries again,
  /// so scrolling while offline doesn't fire a request per scroll tick.
  Future<void> loadMore({bool retry = false}) async {
    final cur = state.value;
    if (cur == null || cur.nextCursor == null || cur.loadingMore || (cur.loadMoreFailed && !retry)) return;
    state = AsyncData(ProductPage(items: cur.items, nextCursor: cur.nextCursor, loadingMore: true, total: cur.total, facets: cur.facets));
    try {
      final r = await ref.read(apiProvider).get<Json>('/products', query: query.toQuery(cur.nextCursor));
      state = AsyncData(ProductPage(items: [...cur.items, ...r.list('items')], nextCursor: r.strN('nextCursor'), total: cur.total, facets: cur.facets));
    } on ApiException {
      state = AsyncData(ProductPage(items: cur.items, nextCursor: cur.nextCursor, loadMoreFailed: true, total: cur.total, facets: cur.facets));
    }
  }
}

/* ------------------------------------------------------------------ cart (server-priced) */

final cartProvider = sessionScoped(AsyncNotifierProvider<CartNotifier, Json>(CartNotifier.new));

class CartNotifier extends AsyncNotifier<Json> {
  Api get _api => ref.read(apiProvider);

  @override
  Future<Json> build() async {
    if (!ref.watch(sessionProvider.select((s) => s.signedIn))) return const {'items': <Json>[], 'itemCount': 0};
    return _api.get<Json>('/cart');
  }

  int get count => state.value?.integer('itemCount') ?? 0;

  Future<void> add(String variantId, int qty) async {
    state = AsyncData(await _api.post<Json>('/cart/items', {'variantId': variantId, 'qty': qty}));
  }

  /// Latest request per line wins: a slow earlier response can never overwrite a newer quantity.
  final Map<int, int> _qtySeq = {};

  /// Optimistic quantity change; the server's re-priced cart (tiers, savings) replaces it.
  Future<void> setQty(int itemId, int qty) async {
    final seq = (_qtySeq[itemId] ?? 0) + 1;
    _qtySeq[itemId] = seq;
    final prev = state.value;
    if (prev != null) {
      state = AsyncData({
        ...prev,
        'items': [for (final i in prev.list('items')) if (i.integer('id') != itemId || qty > 0) (i.integer('id') == itemId ? {...i, 'qty': qty} : i)],
      });
    }
    try {
      final next = qty <= 0 ? await _api.delete<Json>('/cart/items/$itemId') : await _api.patch<Json>('/cart/items/$itemId', {'qty': qty});
      if (_qtySeq[itemId] == seq) state = AsyncData(next);
    } on ApiException {
      if (prev != null && _qtySeq[itemId] == seq) state = AsyncData(prev);
      rethrow;
    }
  }

  Future<void> saveForLater(int itemId, bool saved) async => state = AsyncData(await _api.patch<Json>('/cart/items/$itemId', {'savedForLater': saved}));
  Future<void> applyPromo(String code) async => state = AsyncData(await _api.post<Json>('/cart/promo', {'code': code}));
  Future<void> removePromo() async => state = AsyncData(await _api.delete<Json>('/cart/promo'));
}

/* ------------------------------------------------------------------ wishlist (optimistic) */

final wishlistProvider = sessionScoped(AsyncNotifierProvider<WishlistNotifier, Set<String>>(WishlistNotifier.new));

class WishlistNotifier extends AsyncNotifier<Set<String>> {
  @override
  Future<Set<String>> build() async {
    if (!ref.watch(sessionProvider.select((s) => s.signedIn))) return <String>{};
    final r = await ref.read(apiProvider).get<Json>('/wishlist');
    return {for (final id in (r['productIds'] as List? ?? const [])) '$id'};
  }

  Future<void> toggle(String productId) async {
    final cur = {...?state.value};
    final on = !cur.contains(productId);
    state = AsyncData(on ? ({...cur, productId}) : ({...cur}..remove(productId)));
    try {
      if (on) {
        await ref.read(apiProvider).post<Json>('/wishlist', {'productId': productId});
      } else {
        await ref.read(apiProvider).delete<Json>('/wishlist?productId=$productId');
      }
    } on ApiException {
      state = AsyncData(cur);
      rethrow;
    }
  }
}

final ordersProvider = FutureProvider<List<Json>>((ref) async => (await ref.read(apiProvider).get<Json>('/me/orders')).list('items'));
final orderProvider = FutureProvider.family<Json, String>((ref, id) => ref.read(apiProvider).get<Json>('/me/orders/$id'));
final loyaltyProvider = FutureProvider<Json>((ref) => ref.read(apiProvider).get<Json>('/me/loyalty'));
