import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:roj_flutter/brand/a_loader.dart';
import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/core/money.dart';
import '../../state/providers.dart';
import 'package:roj_flutter/design/theme.dart';
import 'package:roj_flutter/l10n/strings.dart';
import 'package:roj_flutter/ui/kit.dart';
import '../shared/nav.dart';

const _searchTab = 2;
List<String> _strings(Object? v) => [for (final x in (v as List?) ?? const []) if (x is String && x.trim().isNotEmpty) x];

/* ================================================================ recent searches */

/// Recent searches: saved only when a search is *run* (keyboard, completion, recent/trending tap) or a product is
/// opened from it — never per keystroke. Normalised (trimmed, single spaces, case-insensitive), newest first, 10
/// kept. Signed-in shoppers also sync them to their account, merged on sign-in.
final recentSearchesProvider = NotifierProvider<RecentSearches, List<String>>(RecentSearches.new);

class RecentSearches extends Notifier<List<String>> {
  static const _key = 'sw.recentSearches';
  static const keep = 10;
  Timer? _push;

  static String norm(String q) => q.trim().replaceAll(RegExp(r'\s+'), ' ');

  @override
  List<String> build() {
    ref.onDispose(() => _push?.cancel());
    ref.listen(sessionProvider.select((s) => s.signedIn), (was, now) {
      if (now && was != true) unawaited(_merge());
    });
    if (ref.read(sessionProvider).signedIn) Future.microtask(_merge);
    return ref.read(prefsProvider).getStringList(_key) ?? const [];
  }

  List<String> _dedupe(Iterable<String> xs, int n) {
    final seen = <String>{};
    return [for (final x in xs.map(norm)) if (x.isNotEmpty && seen.add(x.toLowerCase())) x].take(n).toList();
  }

  void add(String q) {
    final v = norm(q);
    if (v.isEmpty) return;
    _set(_dedupe([v, ...state], keep));
  }

  void remove(String q) => _set([for (final x in state) if (x.toLowerCase() != q.toLowerCase()) x]);
  void clear() => _set(const []);

  void _set(List<String> next) {
    state = next;
    ref.read(prefsProvider).setStringList(_key, next);
    if (!ref.read(sessionProvider).signedIn) return;
    _push?.cancel();
    _push = Timer(const Duration(milliseconds: 800), () => ref.read(apiProvider).put<Json>('/me/recent-searches', {'items': state}).then<void>((_) {}, onError: (_) {}));
  }

  Future<void> _merge() async {
    try {
      final server = _strings((await ref.read(apiProvider).get<Json>('/me/recent-searches'))['items']);
      final merged = _dedupe([...state, ...server], 20);
      state = merged.take(keep).toList();
      await ref.read(prefsProvider).setStringList(_key, state);
      await ref.read(apiProvider).put<Json>('/me/recent-searches', {'items': merged});
    } catch (_) {
      // Offline: local history still works and syncs next time.
    }
  }
}

final _trendingProvider = FutureProvider<List<String>>((ref) async => _strings((await ref.read(apiProvider).get<Json>('/search/suggest', query: {'q': ''}))['trending']));

/* ================================================================ results */

/// One submitted search: the words plus everything the shopper refined (sort, filters, removed chips).
class SearchArgs {
  const SearchArgs(this.q, {this.sort, this.filters = const {}, this.noParse = const {}, this.noCorrect = false});
  final String q;
  final String? sort;
  final Map<String, List<String>> filters;
  final Set<String> noParse;
  final bool noCorrect;

  SearchArgs copyWith({String? sort, bool clearSort = false, Map<String, List<String>>? filters, Set<String>? noParse, bool? noCorrect}) =>
      SearchArgs(q, sort: clearSort ? null : (sort ?? this.sort), filters: filters ?? this.filters, noParse: noParse ?? this.noParse, noCorrect: noCorrect ?? this.noCorrect);

  Map<String, dynamic> toQuery(String? cursor) => {
        'q': q,
        'sort': sort,
        'cursor': cursor,
        'limit': 20,
        'view': 'search',
        'event': 'refine', // the submit itself is reported once, by the screen
        if (cursor == null) 'facets': '1',
        if (noParse.isNotEmpty) 'noParse': (noParse.toList()..sort()).join(','),
        if (noCorrect) 'noCorrect': '1',
        for (final e in filters.entries) e.key: e.value.join(','),
      };

  String get _id => jsonEncode([q, sort, filters, (noParse.toList()..sort()), noCorrect]);
  @override
  bool operator ==(Object other) => other is SearchArgs && other._id == _id;
  @override
  int get hashCode => _id.hashCode;
}

class SearchPage {
  const SearchPage({this.items = const [], this.nextCursor, this.total, this.facets = const [], this.priceRange, this.understood = const [], this.corrected, this.firstPage = 0, this.loadingMore = false, this.loadMoreFailed = false});
  final List<Json> items;
  final String? nextCursor;
  final int? total;
  final List<Json> facets;
  final Json? priceRange;
  final List<Json> understood;
  final Json? corrected;

  /// How many rows the first page had — only those reveal; appended pages appear in place.
  final int firstPage;
  final bool loadingMore, loadMoreFailed;

  SearchPage copyWith({List<Json>? items, String? nextCursor, bool clearCursor = false, bool? loadingMore, bool? loadMoreFailed}) => SearchPage(
        items: items ?? this.items, nextCursor: clearCursor ? null : (nextCursor ?? this.nextCursor), total: total, facets: facets, priceRange: priceRange,
        understood: understood, corrected: corrected, firstPage: firstPage, loadingMore: loadingMore ?? false, loadMoreFailed: loadMoreFailed ?? false);
}

final searchResultsProvider = AsyncNotifierProvider.family<SearchResults, SearchPage, SearchArgs>(SearchResults.new);

class SearchResults extends AsyncNotifier<SearchPage> {
  SearchResults(this.args);
  final SearchArgs args;

  @override
  Future<SearchPage> build() async {
    final r = await ref.read(apiProvider).get<Json>('/products', query: args.toQuery(null));
    final items = r.list('items');
    return SearchPage(items: items, nextCursor: r.strN('nextCursor'), total: r.intN('total'), facets: r.list('facets'), priceRange: r.obj('priceRange'), understood: r.list('understood'), corrected: r.obj('corrected'), firstPage: items.length);
  }

  Future<void> loadMore({bool retry = false}) async {
    final cur = state.value;
    if (cur == null || cur.nextCursor == null || cur.loadingMore || (cur.loadMoreFailed && !retry)) return;
    state = AsyncData(cur.copyWith(loadingMore: true));
    try {
      final r = await ref.read(apiProvider).get<Json>('/products', query: args.toQuery(cur.nextCursor));
      state = AsyncData(cur.copyWith(items: [...cur.items, ...r.list('items')], nextCursor: r.strN('nextCursor'), clearCursor: r.strN('nextCursor') == null));
    } on ApiException {
      state = AsyncData(cur.copyWith(loadMoreFailed: true));
    }
  }
}

/* ================================================================ screen */

enum _Phase { idle, typing, results }

/// Search is only about searching: recent + trending when empty, live suggestions while typing, detailed results
/// after submit. Postgres FTS + English stemming + synonyms + trigram typo tolerance on the API.
class SearchScreen extends ConsumerStatefulWidget {
  const SearchScreen({super.key});
  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  final _ctrl = TextEditingController();
  final _focus = FocusNode();
  Timer? _debounce, _busyTimer;
  _Phase _phase = _Phase.idle;
  SearchArgs? _args;
  Json? _suggest;
  String _suggestFor = '';
  int _seq = 0;
  bool _busy = false;
  late bool _list = ref.read(prefsProvider).getString('sw.searchView') != 'grid';

  @override
  void dispose() {
    _debounce?.cancel();
    _busyTimer?.cancel();
    _ctrl.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onChanged(String v) {
    _debounce?.cancel();
    final q = v.trim();
    if (q.isEmpty) {
      _seq++; // a late answer for the old text is ignored
      _busyTimer?.cancel();
      setState(() {
        _phase = _Phase.idle;
        _busy = false;
      });
      return;
    }
    if (_phase != _Phase.typing) setState(() => _phase = _Phase.typing);
    _debounce = Timer(const Duration(milliseconds: 180), () => _fetchSuggest(q));
  }

  /// As-you-type suggestions. Each request has an id; answers for older text are dropped. The search icon becomes
  /// the gold loader only when a request takes longer than 150 ms.
  Future<void> _fetchSuggest(String q) async {
    final id = ++_seq;
    _busyTimer?.cancel();
    _busyTimer = Timer(const Duration(milliseconds: 150), () {
      if (id == _seq && mounted) setState(() => _busy = true);
    });
    try {
      final r = await ref.read(apiProvider).get<Json>('/search/suggest', query: {'q': q});
      if (id != _seq || !mounted) return;
      setState(() {
        _suggest = r;
        _suggestFor = q;
      });
    } catch (_) {
      // Suggestions are a nicety; the shopper can still submit.
    } finally {
      if (id == _seq) {
        _busyTimer?.cancel();
        if (mounted && _busy) setState(() => _busy = false);
      }
    }
  }

  void _submit(String raw) {
    final q = RecentSearches.norm(raw);
    if (q.isEmpty) return;
    _debounce?.cancel();
    _busyTimer?.cancel();
    _seq++;
    _ctrl.value = TextEditingValue(text: q, selection: TextSelection.collapsed(offset: q.length));
    ref.read(recentSearchesProvider.notifier).add(q);
    final args = SearchArgs(q);
    setState(() {
      _phase = _Phase.results;
      _args = args;
      _busy = false;
    });
    _focus.unfocus();
    // One submit event per search the shopper ran (re-sorting or filtering is not another search).
    ref.read(searchResultsProvider(args).future).then((p) => _event('submit', q, results: p.total ?? p.items.length), onError: (_) {});
  }

  void _event(String type, String q, {int? results}) =>
      ref.read(apiProvider).post<Json>('/search/events', {'type': type, 'q': q, 'results': ?results}).then<void>((_) {}, onError: (_) {});

  void _fill(String q) {
    _ctrl.value = TextEditingValue(text: '$q ', selection: TextSelection.collapsed(offset: q.length + 1));
    _focus.requestFocus();
    _onChanged(_ctrl.text);
  }

  void _clear() {
    _ctrl.clear();
    _onChanged('');
    setState(() => _args = null);
    _focus.requestFocus();
  }

  Future<void> _openProduct(Json p, String q) async {
    ref.read(recentSearchesProvider.notifier).add(q);
    _event('click', q);
    await openProduct(context, ref, p);
  }

  void _setList(bool list) {
    setState(() => _list = list);
    ref.read(prefsProvider).setString('sw.searchView', list ? 'list' : 'grid');
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.s;
    ref.listen(tabEventsProvider, (_, e) {
      if (e == null || e.index != _searchTab) return;
      if (e.reselect) {
        _clear(); // a second tap on Search: start over
      } else {
        _focus.requestFocus();
      }
    });
    final dur = context.reduceMotion ? SwMotion.fast : SwMotion.base;
    final body = switch (_phase) {
      _Phase.idle => _Idle(key: const ValueKey('idle'), onSearch: _submit),
      _Phase.typing => _Typing(
          key: const ValueKey('typing'),
          typed: _ctrl.text.trim(),
          data: _suggestFor.isNotEmpty ? _suggest : null,
          onSubmit: _submit,
          onFill: _fill,
          onProduct: (p) => _openProduct(p, _ctrl.text.trim()),
        ),
      _Phase.results => _Results(
          key: const ValueKey('results'),
          args: _args!,
          list: _list,
          onList: _setList,
          onArgs: (a) => setState(() => _args = a),
          onSearch: _submit,
          onProduct: (p) => _openProduct(p, _args!.q),
          related: _suggestFor == _args!.q ? _suggest : null,
        ),
    };
    return PopScope(
      // Back from results returns to editing the same words.
      canPop: _phase != _Phase.results,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || _phase != _Phase.results) return;
        setState(() => _phase = _Phase.typing);
        _focus.requestFocus();
        _fetchSuggest(_ctrl.text.trim());
      },
      child: Scaffold(
        body: SafeArea(
          bottom: false,
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s3, SwSpace.s5, SwSpace.s2),
              child: SwSearchBar(
                controller: _ctrl,
                focusNode: _focus,
                autofocus: true,
                busy: _busy,
                hint: s('search.placeholder'),
                onChanged: _onChanged,
                onSubmitted: _submit,
                onTap: () {
                  if (_phase == _Phase.results) {
                    setState(() => _phase = _Phase.typing);
                    _fetchSuggest(_ctrl.text.trim());
                  }
                },
                trailing: _ctrl.text.isEmpty ? null : SwIconButton(icon: Ic.x, size: 40, semanticLabel: s('search.clear'), onPressed: _clear),
              ),
            ),
            Expanded(
              child: AnimatedSwitcher(
                duration: dur,
                switchInCurve: SwMotion.atelier,
                switchOutCurve: SwMotion.atelier,
                layoutBuilder: (cur, prev) => Stack(alignment: Alignment.topCenter, children: [...prev, ?cur]),
                child: body,
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

/* ================================================================ idle */

class _Idle extends ConsumerWidget {
  const _Idle({super.key, required this.onSearch});
  final ValueChanged<String> onSearch;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final recent = ref.watch(recentSearchesProvider);
    final trending = ref.watch(_trendingProvider).value ?? const <String>[];
    if (recent.isEmpty && trending.isEmpty) {
      return ListView(keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag, children: [
        EmptyState(title: s('search.idle.title'), body: s('search.idle.body'), icon: Ic.search),
      ]);
    }
    return ListView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: EdgeInsets.fromLTRB(0, SwSpace.s2, 0, SwSpace.s8 + context.bottomInset),
      children: [
        if (recent.isNotEmpty) ...[
          _Label(s('search.recent'), action: s('search.clearAll'), onAction: () => ref.read(recentSearchesProvider.notifier).clear()),
          for (final r in recent) _RecentRow(key: ValueKey('recent-${r.toLowerCase()}'), query: r, onTap: () => onSearch(r), onRemove: () => ref.read(recentSearchesProvider.notifier).remove(r)),
        ],
        if (trending.isNotEmpty) ...[
          _Label(s('search.trending')),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: SwSpace.s5),
            child: Wrap(spacing: SwSpace.s2, runSpacing: SwSpace.s2, children: [
              for (final t in trending) ChoiceChipSw(label: t, selected: false, leading: Icon(Ic.flame, size: 14, color: context.sw.accent), onTap: () => onSearch(t)),
            ]),
          ),
        ],
      ],
    );
  }
}

/// 48 dp recent row; removing it folds the row away (size + fade) before the list drops it.
class _RecentRow extends StatefulWidget {
  const _RecentRow({super.key, required this.query, required this.onTap, required this.onRemove});
  final String query;
  final VoidCallback onTap, onRemove;
  @override
  State<_RecentRow> createState() => _RecentRowState();
}

class _RecentRowState extends State<_RecentRow> with SingleTickerProviderStateMixin {
  late final AnimationController _out = AnimationController(vsync: this, duration: SwMotion.base);

  @override
  void dispose() {
    _out.dispose();
    super.dispose();
  }

  Future<void> _remove() async {
    HapticFeedback.selectionClick();
    if (!context.reduceMotion) await _out.forward();
    widget.onRemove();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    final t = CurvedAnimation(parent: ReverseAnimation(_out), curve: SwMotion.atelier);
    return SizeTransition(
      sizeFactor: t,
      axisAlignment: -1,
      child: FadeTransition(
        opacity: t,
        child: PressableLink(
          onTap: widget.onTap,
          loaderOverlay: false,
          semanticLabel: widget.query,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsetsDirectional.only(start: SwSpace.s5, end: SwSpace.s2),
              child: Row(children: [
                Icon(Ic.history, size: 16, color: c.muted),
                const SizedBox(width: SwSpace.s3),
                Expanded(child: Text(widget.query, style: context.type.bodyM, maxLines: 1, overflow: TextOverflow.ellipsis)),
                SwIconButton(icon: Ic.x, size: 40, color: c.muted, semanticLabel: context.s('search.removeRecent', {'q': widget.query}), onPressed: _remove),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/* ================================================================ typing */

class _Typing extends ConsumerWidget {
  const _Typing({super.key, required this.typed, required this.data, required this.onSubmit, required this.onFill, required this.onProduct});
  final String typed;
  final Json? data;
  final ValueChanged<String> onSubmit, onFill;
  final Future<void> Function(Json) onProduct;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final d = data ?? const <String, dynamic>{};
    final completions = [for (final c in _strings(d['completions'] ?? d['queries'])) if (c.toLowerCase() != typed.toLowerCase()) c].take(6).toList();
    final cats = d.list('categories').take(4).toList();
    final brands = d.list('brands').take(3).toList();
    final products = d.list('products').take(4).toList();
    return ListView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: EdgeInsets.only(bottom: SwSpace.s8 + context.bottomInset),
      children: [
        // The typed words themselves first: the keyboard's Search does the same.
        _FadeIn(key: ValueKey('q-$typed'), child: _CompletionRow(text: typed, typed: typed, onTap: () => onSubmit(typed), onFill: null)),
        for (final c in completions) _FadeIn(key: ValueKey('c-$c'), child: _CompletionRow(text: c, typed: typed, onTap: () => onSubmit(c), onFill: () => onFill(c))),
        if (cats.isNotEmpty) ...[
          _Label(s('search.section.categories')),
          for (final c in cats)
            _FadeIn(
              key: ValueKey('cat-${c.str('id')}'),
              child: _SuggestRow(
                icon: Ic.layoutGrid,
                title: c.str('name'),
                subtitle: c.strN('context'),
                onTap: () => context.push(Uri(path: '/c/${c.str('slug')}', queryParameters: {'title': c.str('name')}).toString()),
              ),
            ),
        ],
        if (brands.isNotEmpty) ...[
          _Label(s('search.section.brands')),
          for (final b in brands)
            _FadeIn(
              key: ValueKey('brand-${b.str('id')}'),
              child: _SuggestRow(icon: Ic.tag, title: b.str('name'), onTap: () => context.push(Uri(path: '/c/all', queryParameters: {'brand': b.str('slug'), 'title': b.str('name')}).toString())),
            ),
        ],
        if (products.isNotEmpty) ...[
          _Label(s('search.section.products')),
          for (final p in products) _FadeIn(key: ValueKey('p-${p.str('id')}'), child: _ProductSuggestion(product: p, onTap: () => onProduct(p))),
        ],
      ],
    );
  }
}

/// Suggestion rows arrive with a short fade (SwMotion.fast); in place under Reduce Motion.
class _FadeIn extends StatelessWidget {
  const _FadeIn({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
        tween: Tween(begin: context.reduceMotion ? 1 : 0, end: 1),
        duration: SwMotion.fast,
        curve: SwMotion.decelerate,
        builder: (_, v, ch) => Opacity(opacity: v, child: ch),
        child: child,
      );
}

/// A completion: what was typed in regular weight, the rest in bold; ↖ fills the field without searching.
class _CompletionRow extends StatelessWidget {
  const _CompletionRow({required this.text, required this.typed, required this.onTap, required this.onFill});
  final String text, typed;
  final VoidCallback onTap;
  final VoidCallback? onFill;
  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    final base = context.type.bodyM.copyWith(color: c.ink);
    final starts = text.toLowerCase().startsWith(typed.toLowerCase()) && typed.isNotEmpty;
    return PressableLink(
      onTap: onTap,
      loaderOverlay: false,
      semanticLabel: text,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsetsDirectional.only(start: SwSpace.s5, end: SwSpace.s2),
          child: Row(children: [
            Icon(Ic.search, size: 16, color: c.muted),
            const SizedBox(width: SwSpace.s3),
            Expanded(
              child: Text.rich(
                TextSpan(style: base, children: [
                  if (starts) TextSpan(text: text.substring(0, typed.length)),
                  TextSpan(text: starts ? text.substring(typed.length) : text, style: const TextStyle(fontWeight: FontWeight.w700)),
                ]),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (onFill != null)
              Transform.rotate(
                angle: math.pi / 4, // ← turned to ↖ ("put this in the field")
                child: SwIconButton(icon: Ic.arrowLeft, size: 40, color: c.muted, semanticLabel: context.s('search.fill', {'q': text}), onPressed: onFill),
              )
            else
              const SizedBox(width: 40),
          ]),
        ),
      ),
    );
  }
}

class _SuggestRow extends StatelessWidget {
  const _SuggestRow({required this.icon, required this.title, required this.onTap, this.subtitle});
  final IconData icon;
  final String title;
  final String? subtitle;
  final FutureOr<void> Function() onTap;
  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    return PressableLink(
      onTap: onTap,
      loaderOverlay: false,
      semanticLabel: subtitle == null ? title : '$title, $subtitle',
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 52),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: SwSpace.s5, vertical: SwSpace.s1_5),
          child: Row(children: [
            Container(width: 32, height: 32, decoration: BoxDecoration(color: c.blush, shape: BoxShape.circle), alignment: Alignment.center, child: Icon(icon, size: 15, color: c.ink)),
            const SizedBox(width: SwSpace.s3),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(title, style: context.type.bodyM.copyWith(color: c.ink), maxLines: 1, overflow: TextOverflow.ellipsis),
                if (subtitle?.isNotEmpty == true) Text(subtitle!, style: context.type.caption.copyWith(color: c.muted), maxLines: 1, overflow: TextOverflow.ellipsis),
              ]),
            ),
            Icon(Ic.chevronRight, size: 16, color: c.subtle),
          ]),
        ),
      ),
    );
  }
}

/// Compact product suggestion: 48×60 photo, brand, title, price.
class _ProductSuggestion extends ConsumerWidget {
  const _ProductSuggestion({required this.product, required this.onTap});
  final Json product;
  final FutureOr<void> Function() onTap;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.sw;
    return PressableLink(
      onTap: onTap,
      onPressDown: () => ref.read(productProvider(product.str('slug')).future).ignore(),
      semanticLabel: product.str('title'),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: SwSpace.s5, vertical: SwSpace.s2),
        child: Row(children: [
          SizedBox(width: 48, height: 60, child: SwImage(product.obj('cover'), aspectRatio: 4 / 5, radius: SwRadius.sm)),
          const SizedBox(width: SwSpace.s3),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(caps(product.obj('brand')?.str('name') ?? ''), style: context.type.labelS.copyWith(color: c.muted), maxLines: 1, overflow: TextOverflow.ellipsis),
              const SizedBox(height: 2),
              Text(product.str('title'), style: context.type.bodyS.copyWith(color: c.ink), maxLines: 1, overflow: TextOverflow.ellipsis),
              const SizedBox(height: 2),
              PriceTag(product.obj('price'), range: product.obj('priceRange'), size: PriceSize.s, showBulk: false),
            ]),
          ),
        ]),
      ),
    );
  }
}

/* ================================================================ results */

class _Results extends ConsumerStatefulWidget {
  const _Results({super.key, required this.args, required this.list, required this.onList, required this.onArgs, required this.onSearch, required this.onProduct, this.related});
  final SearchArgs args;
  final bool list;
  final ValueChanged<bool> onList;
  final ValueChanged<SearchArgs> onArgs;
  final ValueChanged<String> onSearch;
  final Future<void> Function(Json) onProduct;
  final Json? related;
  @override
  ConsumerState<_Results> createState() => _ResultsState();
}

class _ResultsState extends ConsumerState<_Results> {
  SearchPage? _last; // keeps the filter bar steady while a refined search loads

  @override
  Widget build(BuildContext context) {
    final args = widget.args;
    final page = ref.watch(searchResultsProvider(args));
    if (page.value != null) _last = page.value;
    final bar = _FilterBar(args: args, page: page.value ?? _last, list: widget.list, onList: widget.onList, onArgs: widget.onArgs);
    final Widget content = page.when(
      skipLoadingOnRefresh: true,
      skipLoadingOnReload: true,
      loading: () => const _ResultsSkeleton(),
      error: (e, _) => ListView(children: [LoadError(error: e, onRetry: () => ref.invalidate(searchResultsProvider(args)))]),
      data: (pg) => pg.items.isEmpty ? _NoResults(q: args.q, related: widget.related, onSearch: widget.onSearch) : _resultList(pg),
    );
    return Column(children: [
      bar,
      Expanded(
        child: AnimatedSwitcher(
          duration: context.reduceMotion ? Duration.zero : SwMotion.base,
          child: KeyedSubtree(key: ValueKey('${args.hashCode}-${page.isLoading}-${widget.list}'), child: content),
        ),
      ),
    ]);
  }

  Widget _resultList(SearchPage pg) {
    final s = ref.s;
    final c = context.sw;
    final args = widget.args;
    final wish = ref.watch(wishlistProvider).value ?? const <String>{};
    final notifier = ref.read(searchResultsProvider(args).notifier);
    final count = pg.total ?? pg.items.length;
    final shownQ = pg.corrected?.strN('to') ?? args.q;
    final header = Padding(
      padding: const EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s1, SwSpace.s5, SwSpace.s2),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(s('search.resultsFor', {'count': count, 'q': shownQ}), style: context.type.caption.copyWith(color: c.muted)),
        if (pg.corrected != null) ...[
          const SizedBox(height: SwSpace.s1),
          Text.rich(TextSpan(style: context.type.bodyS.copyWith(color: c.ink), children: [
            TextSpan(text: '${s('search.showingFor')} '),
            TextSpan(text: pg.corrected!.str('to'), style: const TextStyle(fontWeight: FontWeight.w700)),
          ])),
          PressableLink(
            onTap: () => widget.onArgs(args.copyWith(noCorrect: true)),
            loaderOverlay: false,
            semanticLabel: s('search.insteadFor', {'q': args.q}),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: SwSpace.s1),
              child: Text(s('search.insteadFor', {'q': args.q}), style: context.type.caption.copyWith(color: c.ink, decoration: TextDecoration.underline, decorationColor: c.accent)),
            ),
          ),
        ],
      ]),
    );
    final w = MediaQuery.sizeOf(context).width;
    return NotificationListener<ScrollNotification>(
      onNotification: (n) {
        if (n.metrics.axis == Axis.vertical && n.metrics.extentAfter < 600) notifier.loadMore();
        return false;
      },
      child: CustomScrollView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        slivers: [
          SliverToBoxAdapter(child: header),
          if (widget.list)
            SliverList.separated(
              itemCount: pg.items.length,
              separatorBuilder: (_, _) => const Padding(padding: EdgeInsets.symmetric(horizontal: SwSpace.s5), child: Hairline()),
              itemBuilder: (context, i) {
                final p = pg.items[i];
                final row = SearchResultCard(
                  product: p,
                  wishlisted: wish.contains(p.str('id')),
                  onTap: () => widget.onProduct(p),
                  onPressDown: () => ref.read(productProvider(p.str('slug')).future).ignore(),
                  onWishlist: () => toggleWishlist(context, ref, p.str('id')),
                );
                // Rows rise in on the first page only; later pages append in place.
                return Reveal(key: ValueKey(p.str('id')), index: math.min(i, 6), offset: 10, animate: i < pg.firstPage, child: row);
              },
            )
          else
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s2, SwSpace.s5, 0),
              sliver: SliverGrid.builder(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 2,
                  mainAxisSpacing: SwSpace.s6,
                  crossAxisSpacing: SwSpace.s4,
                  mainAxisExtent: productCardExtent(context, (w - SwSpace.s5 * 2 - SwSpace.s4) / 2),
                ),
                itemCount: pg.items.length,
                itemBuilder: (context, i) {
                  final p = pg.items[i];
                  return Reveal(
                    key: ValueKey(p.str('id')),
                    index: i < 6 ? i : i % 2,
                    animate: i < pg.firstPage,
                    child: ProductCard(product: p, hero: true, wishlisted: wish.contains(p.str('id')), onTap: () => widget.onProduct(p), onWishlist: () => toggleWishlist(context, ref, p.str('id'))),
                  );
                },
              ),
            ),
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(0, SwSpace.s6, 0, SwSpace.s8 + context.bottomInset),
              child: Center(
                child: pg.loadingMore
                    ? ALoader(size: ALoaderSize.sm, semanticLabel: s('common.loading'))
                    : pg.loadMoreFailed
                        ? SwButton(label: s('common.retry'), icon: Ic.refreshCw, variant: SwButtonVariant.ghost, onPressed: () => notifier.loadMore(retry: true))
                        : const SizedBox.shrink(),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ResultsSkeleton extends StatelessWidget {
  const _ResultsSkeleton();
  @override
  Widget build(BuildContext context) {
    return SkeletonList(
      count: 5,
      gap: 0,
      padding: const EdgeInsets.only(top: SwSpace.s6),
      itemBuilder: (_, i) => Column(children: [
        if (i > 0) const Padding(padding: EdgeInsets.symmetric(horizontal: SwSpace.s5), child: Hairline()),
        const SearchResultSkeleton(),
      ]),
    );
  }
}

class _NoResults extends ConsumerWidget {
  const _NoResults({required this.q, required this.related, required this.onSearch});
  final String q;
  final Json? related;
  final ValueChanged<String> onSearch;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final trending = ref.watch(_trendingProvider).value ?? const <String>[];
    final completions = _strings(related?['completions']);
    final cats = related?.list('categories') ?? const <Json>[];
    final chips = <Widget>[
      for (final c in completions.take(3)) ChoiceChipSw(label: c, selected: false, leading: Icon(Ic.search, size: 14, color: context.sw.muted), onTap: () => onSearch(c)),
      for (final c in cats.take(3))
        ChoiceChipSw(
          label: c.str('name'),
          selected: false,
          leading: Icon(Ic.layoutGrid, size: 14, color: context.sw.muted),
          onTap: () => context.push(Uri(path: '/c/${c.str('slug')}', queryParameters: {'title': c.str('name')}).toString()),
        ),
      for (final t in trending.take(5)) ChoiceChipSw(label: t, selected: false, leading: Icon(Ic.flame, size: 14, color: context.sw.accent), onTap: () => onSearch(t)),
    ];
    return ListView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: EdgeInsets.only(bottom: SwSpace.s8 + context.bottomInset),
      children: [
        EmptyState(title: s('search.noMatch.title', {'q': q}), body: s('search.noMatch.body'), icon: Ic.search),
        if (chips.isNotEmpty) ...[
          _Label(s('search.try')),
          Padding(padding: const EdgeInsets.symmetric(horizontal: SwSpace.s5), child: Wrap(spacing: SwSpace.s2, runSpacing: SwSpace.s2, children: chips)),
        ],
      ],
    );
  }
}

class _Label extends StatelessWidget {
  const _Label(this.text, {this.action, this.onAction});
  final String text;
  final String? action;
  final VoidCallback? onAction;
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s6, SwSpace.s5, SwSpace.s2),
      child: Row(children: [
        Expanded(child: Semantics(header: true, child: Text(caps(text), style: context.type.label.copyWith(color: context.sw.muted)))),
        if (action != null)
          PressableLink(
            onTap: onAction,
            loaderOverlay: false,
            semanticLabel: action,
            child: Padding(padding: const EdgeInsets.symmetric(vertical: SwSpace.s2), child: Text(action!, style: context.type.caption.copyWith(decoration: TextDecoration.underline))),
          ),
      ]),
    );
  }
}

/* ================================================================ filter bar & sheets */

class _FilterBar extends ConsumerWidget {
  const _FilterBar({required this.args, required this.page, required this.list, required this.onList, required this.onArgs});
  final SearchArgs args;
  final SearchPage? page;
  final bool list;
  final ValueChanged<bool> onList;
  final ValueChanged<SearchArgs> onArgs;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final c = context.sw;
    final understood = page?.understood ?? const <Json>[];
    final f = args.filters;
    final active = [for (final e in f.entries) if (!const {'minPrice', 'maxPrice'}.contains(e.key)) for (final v in e.value) (e.key, v)];
    final price = f['minPrice'] != null || f['maxPrice'] != null;
    final label = {for (final fc in page?.facets ?? const <Json>[]) for (final v in fc.list('values')) '${fc.str('key')}:${v.str('value')}': v.str('label')};
    Widget x(Color col) => Icon(Ic.x, size: 12, color: col);
    final chips = <Widget>[
      // Words the API read as filters ("Black ×", "Under 50,000 ×"): removing one re-runs without it.
      for (final u in understood)
        ChoiceChipSw(
          dense: true,
          selected: true,
          label: u.str('label'),
          trailing: x(c.onInk),
          semanticLabel: s('search.removeFilter', {'label': u.str('label')}),
          onTap: () => onArgs(args.copyWith(noParse: {...args.noParse, u.str('key')})),
        ),
      ChoiceChipSw(dense: true, label: s('search.filters'), selected: f.isNotEmpty, leading: Icon(Ic.slidersHorizontal, size: 14, color: f.isNotEmpty ? c.onInk : c.ink), onTap: () => _openFilters(context, ref)),
      ChoiceChipSw(dense: true, label: args.sort == null ? s('search.sort') : s('sort.${args.sort}'), selected: args.sort != null, leading: Icon(Ic.arrowUpDown, size: 14, color: args.sort != null ? c.onInk : c.ink), onTap: () => _openSort(context, ref)),
      if (price)
        ChoiceChipSw(
          dense: true,
          selected: true,
          label: _priceLabel(f),
          trailing: x(c.onInk),
          onTap: () => onArgs(args.copyWith(filters: {...f}..remove('minPrice')..remove('maxPrice'))),
        ),
      for (final (k, v) in active)
        ChoiceChipSw(
          dense: true,
          selected: true,
          label: k == 'inStock' ? s('filter.availability') : (label['$k:$v'] ?? v),
          trailing: x(c.onInk),
          onTap: () => onArgs(args.copyWith(filters: {...f, k: [...f[k]!]..remove(v)}..removeWhere((_, l) => l.isEmpty))),
        ),
    ];
    final h = math.max(36.0, MediaQuery.textScalerOf(context).scale(20) + 14) + SwSpace.s2 * 2;
    return SizedBox(
      height: h,
      child: Row(children: [
        Expanded(
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsetsDirectional.only(start: SwSpace.s5, end: SwSpace.s2, top: SwSpace.s2, bottom: SwSpace.s2),
            itemCount: chips.length,
            separatorBuilder: (_, _) => const SizedBox(width: SwSpace.s2),
            itemBuilder: (_, i) => chips[i],
          ),
        ),
        SwIconButton(icon: list ? Ic.layoutGrid : Ic.listFilter, semanticLabel: list ? s('search.viewGrid') : s('search.viewList'), onPressed: () => onList(!list)),
        const SizedBox(width: SwSpace.s2),
      ]),
    );
  }

  String _priceLabel(Map<String, List<String>> f) {
    final cur = page?.items.firstOrNull?.obj('price')?.str('currency', 'TZS') ?? 'TZS';
    final lo = int.tryParse(f['minPrice']?.first ?? '');
    final hi = int.tryParse(f['maxPrice']?.first ?? '');
    return [if (lo != null) formatMoney(lo, cur), if (hi != null) formatMoney(hi, cur)].join(' – ');
  }

  void _openSort(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    showSwSheet<void>(context, title: s('search.sort'), builder: (ctx) {
      return Padding(
        padding: EdgeInsets.fromLTRB(SwSpace.s5, 0, SwSpace.s5, SwSpace.s6 + ctx.safe.bottom),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          for (final k in ['relevance', 'newest', 'price_asc', 'price_desc', 'popular'])
            PressableLink(
              loaderOverlay: false,
              scale: false,
              semanticLabel: s('sort.$k'),
              onTap: () {
                onArgs(k == 'relevance' ? args.copyWith(clearSort: true) : args.copyWith(sort: k));
                Navigator.pop(ctx);
              },
              child: SizedBox(
                height: 52,
                child: Row(children: [
                  Expanded(child: Text(s('sort.$k'), style: ctx.type.bodyM)),
                  if ((args.sort ?? 'relevance') == k) Icon(Ic.check, size: 18, color: ctx.sw.ink),
                ]),
              ),
            ),
        ]),
      );
    });
  }

  /// Built from the API's facets for this search (with counts): category, brand, sizes, colours (hex), shades,
  /// attributes, a price range and in-stock — nothing hard-coded.
  void _openFilters(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final facets = page?.facets ?? const <Json>[];
    final range = page?.priceRange;
    final cur = page?.items.firstOrNull?.obj('price')?.str('currency', 'TZS') ?? 'TZS';
    var draft = {for (final e in args.filters.entries) e.key: [...e.value]};
    String title(Json f) => switch (f.str('key')) {
          'category' => s('filter.category'),
          'brand' => s('filter.brand'),
          'sizes' => s('filter.size'),
          'colors' => s('filter.color'),
          'shades' => s('filter.shade'),
          _ => f.str('label'),
        };
    showSwSheet<void>(context, title: s('search.filters'), expand: true, builder: (ctx) {
      return StatefulBuilder(builder: (ctx, setS) {
        final c = ctx.sw;
        void toggle(String k, String v, {bool single = false}) => setS(() {
              final l = draft[k] ?? <String>[];
              if (l.contains(v)) {
                l.remove(v);
              } else {
                if (single) l.clear();
                l.add(v);
              }
              draft[k] = l;
            });
        bool on(String k, String v) => draft[k]?.contains(v) ?? false;
        final lo = (range?.integer('min') ?? 0).toDouble();
        final hi = (range?.integer('max') ?? 0).toDouble();
        final selLo = double.tryParse(draft['minPrice']?.firstOrNull ?? '')?.clamp(lo, hi) ?? lo;
        final selHi = double.tryParse(draft['maxPrice']?.firstOrNull ?? '')?.clamp(selLo, hi) ?? hi;
        return Column(mainAxisSize: MainAxisSize.min, children: [
          Flexible(
            child: ListView(shrinkWrap: true, padding: const EdgeInsets.symmetric(horizontal: SwSpace.s5), children: [
              for (final f in facets)
                if (f.list('values').isNotEmpty) ...[
                  _SheetLabel(title(f)),
                  Wrap(spacing: SwSpace.s2, runSpacing: SwSpace.s2, children: [
                    for (final v in f.list('values'))
                      ChoiceChipSw(
                        dense: true,
                        label: v.str('label', v.str('value')),
                        selected: on(f.str('key'), v.str('value')),
                        leading: v.strN('hex') != null
                            ? Container(width: 12, height: 12, decoration: BoxDecoration(shape: BoxShape.circle, color: hexColor(v.strN('hex')), border: Border.all(color: c.hairline)))
                            : null,
                        trailing: Text('${v.integer('count')}', style: ctx.type.caption.copyWith(color: on(f.str('key'), v.str('value')) ? c.onInk.withValues(alpha: 0.7) : c.muted)),
                        onTap: () => toggle(f.str('key'), v.str('value'), single: f.str('key') == 'category'),
                      ),
                  ]),
                ],
              if (hi > lo) ...[
                _SheetLabel(s('filter.price')),
                Text('${formatMoney(selLo.round(), cur)} – ${formatMoney(selHi.round(), cur)}', style: ctx.type.bodyS.copyWith(color: c.ink)),
                RangeSlider(
                  values: RangeValues(selLo, selHi),
                  min: lo,
                  max: hi,
                  activeColor: c.ink,
                  inactiveColor: c.hairline,
                  onChanged: (r) => setS(() {
                    final step = math.max(1000, ((hi - lo) / 50).round());
                    final a = (r.start / step).round() * step;
                    final b = (r.end / step).round() * step;
                    if (a <= lo) {
                      draft.remove('minPrice');
                    } else {
                      draft['minPrice'] = ['$a'];
                    }
                    if (b >= hi) {
                      draft.remove('maxPrice');
                    } else {
                      draft['maxPrice'] = ['$b'];
                    }
                  }),
                ),
              ],
              _SheetLabel(s('filter.availability')),
              Row(children: [
                Expanded(child: Text(s('filter.availability'), style: ctx.type.bodyM)),
                Switch.adaptive(value: on('inStock', 'true'), activeTrackColor: c.ink, onChanged: (_) => toggle('inStock', 'true')),
              ]),
            ]),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s4, SwSpace.s5, SwSpace.s4 + ctx.safe.bottom),
            child: Row(children: [
              SwButton(label: s('search.clearAll'), variant: SwButtonVariant.ghost, onPressed: () => setS(() => draft = {})),
              const SizedBox(width: SwSpace.s3),
              Expanded(
                child: SwButton(
                  label: s('search.apply'),
                  large: true,
                  expand: true,
                  onPressed: () {
                    onArgs(args.copyWith(filters: draft..removeWhere((_, l) => l.isEmpty)));
                    Navigator.pop(ctx);
                  },
                ),
              ),
            ]),
          ),
        ]);
      });
    });
  }
}

class _SheetLabel extends StatelessWidget {
  const _SheetLabel(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: SwSpace.s6, bottom: SwSpace.s3),
        child: Text(caps(text), style: context.type.label.copyWith(color: context.sw.muted)),
      );
}
