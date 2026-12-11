import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:roj_flutter/brand/a_loader.dart';
import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/core/geo.dart';
import 'package:roj_flutter/core/money.dart';
import 'package:roj_flutter/design/theme.dart';
import 'package:roj_flutter/l10n/strings.dart';
import 'package:roj_flutter/ui/kit.dart';
import 'package:roj_flutter/ui/sw_map.dart';

import '../state/rider_state.dart';
import 'widgets.dart';

final historyFilterProvider = NotifierProvider<HistoryFilter, String>(HistoryFilter.new);

class HistoryFilter extends Notifier<String> {
  @override
  String build() => '';
  void set(String v) => state = v;
}

/// History: every delivery grouped by day, filtered by completed / cancelled / handed back.
class HistoryScreen extends ConsumerWidget {
  const HistoryScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final c = context.sw;
    final filter = ref.watch(historyFilterProvider);
    final h = ref.watch(historyProvider(filter));
    return Scaffold(
      body: SwRefresh(
        edgeOffset: context.safe.top,
        onRefresh: () => ref.refresh(historyProvider(filter).future),
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(SwSpace.s5, context.safe.top + SwSpace.s4, SwSpace.s5, SwSpace.s4),
              sliver: SliverToBoxAdapter(child: Text(s('rapp.tab.history'), style: context.type.displayM)),
            ),
            SliverToBoxAdapter(
              child: SizedBox(
                height: 40,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: SwSpace.s5),
                  children: [
                    for (final (k, label) in [
                      ('', s('rapp.history.all')),
                      ('completed', s('rapp.history.completed')),
                      ('cancelled', s('rapp.history.cancelled')),
                      ('released', s('rapp.history.released')),
                    ])
                      Padding(
                        padding: const EdgeInsets.only(right: SwSpace.s2),
                        child: ChoiceChipSw(
                          key: ValueKey('filter-$k'),
                          label: label,
                          dense: true,
                          selected: filter == k,
                          onTap: () => ref.read(historyFilterProvider.notifier).set(k),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            ...h.when(
              skipLoadingOnRefresh: true,
              loading: () => [const SliverFillRemaining(hasScrollBody: false, child: ALoaderBlock())],
              error: (e, _) => [
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: EmptyState(title: s('common.error.title'), body: e is ApiException ? e.message : null),
                ),
              ],
              data: (d) {
                final items = d.list('items');
                if (items.isEmpty) {
                  return [
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: EmptyState(icon: Ic.history, title: s('rapp.history.empty')),
                    ),
                  ];
                }
                final groups = <String, List<Json>>{};
                for (final i in items) {
                  final at = DateTime.tryParse(i.str('at'))?.toLocal() ?? DateTime.now();
                  groups.putIfAbsent(dayLabel(s, at), () => []).add(i);
                }
                var n = 0;
                return [
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s2, SwSpace.s5, 120 + context.safe.bottom),
                    sliver: SliverList.list(
                      children: [
                        for (final g in groups.entries) ...[
                          Padding(
                            padding: const EdgeInsets.only(top: SwSpace.s5, bottom: SwSpace.s2),
                            child: Row(
                              children: [
                                Text(caps(g.key), style: context.type.labelS.copyWith(color: c.muted, letterSpacing: 1.2)),
                                const Spacer(),
                                Text(
                                  formatMoney(g.value.fold<int>(0, (a, x) => a + x.integer('earning')), ref.watch(riderProvider).value?.currency ?? 'TZS'),
                                  style: context.type.caption.copyWith(color: c.muted),
                                ),
                              ],
                            ),
                          ),
                          for (final i in g.value)
                            Reveal(
                              index: n++,
                              child: _HistoryRow(item: i),
                            ),
                        ],
                      ],
                    ),
                  ),
                ];
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _HistoryRow extends ConsumerWidget {
  const _HistoryRow({required this.item});
  final Json item;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final c = context.sw;
    final st = item.str('status');
    final at = DateTime.tryParse(item.str('at'))?.toLocal();
    final (bg, fg, icon) = switch (st) {
      'COMPLETED' => (c.successSoft, c.success, Ic.check),
      'RELEASED' => (c.warningSoft, c.warning, Ic.rotateCcw),
      _ => (c.ink.withValues(alpha: 0.05), c.muted, Ic.x),
    };
    final jobId = item.strN('jobId');
    final row = Padding(
      padding: const EdgeInsets.symmetric(vertical: SwSpace.s3),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(shape: BoxShape.circle, color: bg),
            child: Icon(icon, size: 18, color: fg),
          ),
          const SizedBox(width: SwSpace.s3),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${item.str('orderNumber')} · ${item.strN('area') ?? item.str('store')}',
                  style: context.type.titleS,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  [
                    item.str('store'),
                    if (item['distanceMeters'] != null) fmtDistance(item['distanceMeters'] as num?),
                    if (st == 'RELEASED' && item.strN('reason') != null) s('rapp.release.${item.str('reason')}'),
                    if (at != null) hhmm(at),
                  ].where((x) => x.isNotEmpty).join(' · '),
                  style: context.type.caption.copyWith(color: c.muted),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                item.integer('earning') > 0 ? formatMoney(item.integer('earning'), ref.watch(riderProvider).value?.currency ?? 'TZS') : '—',
                style: context.type.priceS,
              ),
              if (item.intN('rating') != null)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Ic.star, size: 12, color: c.accent),
                    const SizedBox(width: 2),
                    Text('${item.integer('rating')}', style: context.type.caption),
                  ],
                ),
            ],
          ),
        ],
      ),
    );
    if (jobId == null) return row;
    return PressableLink(loaderOverlay: false, scale: false, onTap: () => context.push('/history/$jobId'), child: row);
  }
}

/* ================================================================== one past job */

/// A finished delivery: route replay with a scrubber, timeline, items and the earning.
class HistoryJobScreen extends ConsumerWidget {
  const HistoryJobScreen({super.key, required this.jobId});
  final String jobId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final c = context.sw;
    final job = ref.watch(jobDetailProvider(jobId));
    final route = ref.watch(jobRouteProvider(jobId));
    return Scaffold(
      appBar: AppBar(
        leading: SwIconButton(icon: Ic.arrowLeft, semanticLabel: s('common.back'), onPressed: () => context.canPop() ? context.pop() : context.go('/history')),
        title: Text(job.value?.str('orderNumber') ?? '', style: context.type.titleM),
      ),
      body: job.when(
        loading: () => const ALoaderBlock(),
        error: (e, _) => EmptyState(title: s('common.error.title'), body: e is ApiException ? e.message : null),
        data: (j) {
          final cur = j.str('currency', 'TZS');
          final timeline = j.obj('timeline') ?? const {};
          return ListView(
            padding: EdgeInsets.fromLTRB(SwSpace.s5, 0, SwSpace.s5, SwSpace.s10 + context.safe.bottom),
            children: [
              Row(
                children: [
                  JobStatusChip(j.str('status')),
                  const Spacer(),
                  Text(s('rapp.earning'), style: context.type.caption.copyWith(color: c.muted)),
                  const SizedBox(width: SwSpace.s2),
                  Text(formatMoney(j.integer('earning'), cur), style: context.type.priceM),
                ],
              ),
              const SizedBox(height: SwSpace.s4),
              Text(caps(s('rapp.replay')), style: context.type.labelS.copyWith(color: c.muted, letterSpacing: 1.2)),
              const SizedBox(height: SwSpace.s2),
              route.when(
                loading: () => const SizedBox(
                  height: 260,
                  child: Center(child: ALoader(size: ALoaderSize.lg)),
                ),
                error: (_, _) => SizedBox(
                  height: 80,
                  child: Center(
                    child: Text(s('rapp.replay.none'), style: context.type.bodyS.copyWith(color: c.muted)),
                  ),
                ),
                data: (r) => RouteReplay(data: r),
              ),
              const SizedBox(height: SwSpace.s6),
              Text(caps(s('rapp.timeline')), style: context.type.labelS.copyWith(color: c.muted, letterSpacing: 1.2)),
              const SizedBox(height: SwSpace.s2),
              for (final k in const ['accepted', 'started', 'at_store', 'picked_up', 'en_route', 'arrived', 'completed'])
                if (timeline.strN(k) != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: SwSpace.s2),
                    child: Row(
                      children: [
                        Icon(Ic.circleCheck, size: 16, color: c.success),
                        const SizedBox(width: SwSpace.s3),
                        Expanded(child: Text(s('rapp.tl.$k'), style: context.type.bodyS)),
                        Text(hhmm(DateTime.parse(timeline.str(k)).toLocal()), style: context.type.caption.copyWith(color: c.muted)),
                      ],
                    ),
                  ),
              const SizedBox(height: SwSpace.s6),
              Text(caps(s('rapp.items')), style: context.type.labelS.copyWith(color: c.muted, letterSpacing: 1.2)),
              const SizedBox(height: SwSpace.s3),
              for (final i in j.list('items'))
                Padding(
                  padding: const EdgeInsets.only(bottom: SwSpace.s3),
                  child: Row(
                    children: [
                      ItemThumbs(items: [i], size: 44),
                      const SizedBox(width: SwSpace.s2),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('${i.integer('qty')}× ${i.str('title')}', style: context.type.bodyS),
                            if (i.str('options').isNotEmpty) Text(i.str('options'), style: context.type.caption.copyWith(color: c.muted)),
                          ],
                        ),
                      ),
                      Text(formatMoney(i.integer('lineTotal'), cur), style: context.type.priceS),
                    ],
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// The recorded pings on a map with a scrubber: drag (or play) to move the rider along the trip.
class RouteReplay extends StatefulWidget {
  const RouteReplay({super.key, required this.data});
  final Json data;
  @override
  State<RouteReplay> createState() => RouteReplayState();
}

class RouteReplayState extends State<RouteReplay> {
  double t = 1;
  Timer? _play;

  late final List<Json> _pts = widget.data.list('points');
  late final List<LatLngD> _line = [for (final p in _pts) LatLngD(p.dbl('lat'), p.dbl('lng'))];

  int get index => _line.isEmpty ? 0 : (t * (_line.length - 1)).round();

  @override
  void dispose() {
    _play?.cancel();
    super.dispose();
  }

  void _toggle() {
    if (_play != null) {
      _play!.cancel();
      setState(() => _play = null);
      return;
    }
    if (t >= 1) t = 0;
    HapticFeedback.selectionClick();
    _play = Timer.periodic(const Duration(milliseconds: 50), (_) {
      setState(() => t = (t + 0.01).clamp(0, 1));
      if (t >= 1) {
        _play?.cancel();
        setState(() => _play = null);
      }
    });
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    final s = context.s;
    if (_line.length < 2) {
      return Container(
        height: 80,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: c.ink.withValues(alpha: 0.04), borderRadius: BorderRadius.circular(SwRadius.md)),
        child: Text(s('rapp.replay.none'), style: context.type.bodyS.copyWith(color: c.muted)),
      );
    }
    final i = index;
    final at = DateTime.tryParse(_pts[i].str('at'))?.toLocal();
    final store = LatLngD.fromJson(widget.data['store']);
    final drop = LatLngD.fromJson(widget.data['dropoff']);
    return Column(
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(SwRadius.md),
          child: SizedBox(
            height: 260,
            child: SwMap(
              fitKey: 'replay',
              interactive: false,
              padding: const EdgeInsets.all(28),
              markers: [
                if (store != null) SwMarker('store', PinKind.store, store),
                if (drop != null) SwMarker('client', PinKind.client, drop),
                SwMarker('me', PinKind.rider, _line[i], heading: _pts[i]['heading'] == null ? null : _pts[i].dbl('heading')),
              ],
              routes: [SwRoute('done', _line.sublist(0, i + 1)), if (i < _line.length - 1) SwRoute('rest', _line.sublist(i), faded: true)],
            ),
          ),
        ),
        const SizedBox(height: SwSpace.s2),
        Row(
          children: [
            SwIconButton(
              icon: _play != null ? Ic.pause : Ic.play,
              semanticLabel: _play != null ? s('rapp.replay.pause') : s('rapp.replay.play'),
              onPressed: _toggle,
            ),
            Expanded(
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  activeTrackColor: c.accent,
                  inactiveTrackColor: c.hairline,
                  thumbColor: c.ink,
                  overlayColor: c.accent.withValues(alpha: 0.15),
                  trackHeight: 3,
                ),
                child: Slider(key: const ValueKey('replay-scrubber'), value: t, onChanged: (v) => setState(() => t = v)),
              ),
            ),
            SizedBox(
              width: 48,
              child: Text(
                at == null ? '' : hhmm(at),
                style: context.type.caption.copyWith(color: c.muted),
                textAlign: TextAlign.end,
              ),
            ),
          ],
        ),
      ],
    );
  }
}
