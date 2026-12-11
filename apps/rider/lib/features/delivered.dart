import 'dart:math' as math;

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

import '../state/rider_state.dart';
import 'widgets.dart';

/// Delivered: what I earned (today / week / month), the last 7 days as bars, per-job earnings, ratings, payouts.
class DeliveredScreen extends ConsumerWidget {
  const DeliveredScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final c = context.sw;
    final h = ref.watch(historyProvider('completed'));
    final cur = ref.watch(riderProvider).value?.currency ?? 'TZS';
    return Scaffold(
      body: SwRefresh(
        edgeOffset: context.safe.top,
        onRefresh: () => ref.refresh(historyProvider('completed').future),
        child: h.when(
          skipLoadingOnRefresh: true,
          loading: () => const ALoaderBlock(),
          error: (e, _) => ListView(
            children: [EmptyState(title: s('common.error.title'), body: e is ApiException ? e.message : null)],
          ),
          data: (d) {
            final sum = d.obj('summary') ?? const {};
            final week = fillWeek(d.list('week'));
            final rating = d.obj('rating') ?? const {};
            return ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.fromLTRB(SwSpace.s5, context.safe.top + SwSpace.s4, SwSpace.s5, 120 + context.safe.bottom),
              children: [
                Text(s('rapp.tab.delivered'), style: context.type.displayM),
                const SizedBox(height: SwSpace.s5),
                // Totals
                Container(
                  padding: const EdgeInsets.all(SwSpace.s5),
                  decoration: BoxDecoration(color: c.ink, borderRadius: BorderRadius.circular(SwRadius.md)),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(caps(s('rapp.delivered.week')), style: context.type.label.copyWith(color: c.accent)),
                      const SizedBox(height: SwSpace.s1),
                      CountUpMoney(
                        sum.obj('week')?.integer('earnings') ?? 0,
                        currency: cur,
                        style: context.type.displayL.copyWith(color: c.onInk),
                      ),
                      Text(
                        s('rider.tripCount', {'count': sum.obj('week')?.integer('deliveries') ?? 0}),
                        style: context.type.caption.copyWith(color: c.onInk.withValues(alpha: 0.7)),
                      ),
                      const SizedBox(height: SwSpace.s4),
                      Row(
                        children: [
                          _Mini(label: s('rapp.today'), value: formatMoney(sum.obj('today')?.integer('earnings') ?? 0, cur)),
                          _Mini(label: s('rapp.delivered.month'), value: formatMoney(sum.obj('month')?.integer('earnings') ?? 0, cur)),
                          _Mini(label: s('rapp.today.distance'), value: fmtDistance(sum.obj('month')?.integer('distance') ?? 0)),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: SwSpace.s4),
                WeekBars(week: week, currency: cur),
                if (d.obj('balance') != null) ...[const SizedBox(height: SwSpace.s4), _Balance(balance: d.obj('balance')!, currency: cur)],
                SectionHeader(
                  s('rapp.ratings'),
                  padding: const EdgeInsets.only(top: SwSpace.s8, bottom: SwSpace.s3),
                ),
                _Ratings(rating: rating, items: d.list('ratings')),
                SectionHeader(
                  s('rapp.delivered.perJob'),
                  padding: const EdgeInsets.only(top: SwSpace.s8, bottom: SwSpace.s2),
                ),
                if (d.list('items').isEmpty)
                  Text(s('rapp.delivered.empty'), style: context.type.bodyS.copyWith(color: c.muted))
                else
                  for (final (k, j) in d.list('items').take(30).indexed)
                    Reveal(
                      index: k,
                      child: PressableLink(
                        loaderOverlay: false,
                        scale: false,
                        onTap: () => context.push('/history/${j.str('jobId')}'),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: SwSpace.s3),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      '${j.str('orderNumber')} · ${j.strN('area') ?? j.str('store')}',
                                      style: context.type.titleS,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    Text(
                                      [
                                        dayLabel(s, DateTime.parse(j.str('at')).toLocal()),
                                        j.str('store'),
                                        if (j['distanceMeters'] != null) fmtDistance(j['distanceMeters'] as num?),
                                      ].join(' · '),
                                      style: context.type.caption.copyWith(color: c.muted),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ],
                                ),
                              ),
                              Text(formatMoney(j.integer('earning'), cur), style: context.type.priceS),
                            ],
                          ),
                        ),
                      ),
                    ),
                if (d.list('payouts').isNotEmpty) ...[
                  SectionHeader(
                    s('rapp.payouts'),
                    padding: const EdgeInsets.only(top: SwSpace.s8, bottom: SwSpace.s2),
                  ),
                  for (final (k, p) in d.list('payouts').indexed)
                    Reveal(
                      index: k,
                      child: _PayoutRow(p: p),
                    ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

class _Mini extends StatelessWidget {
  const _Mini({required this.label, required this.value});
  final String label, value;
  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.only(right: SwSpace.s3),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(value, style: context.type.priceS.copyWith(color: c.onInk)),
            ),
            Text(
              caps(label),
              style: context.type.labelS.copyWith(color: c.onInk.withValues(alpha: 0.6)),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }
}

/// The API returns only days with activity; the chart always shows the last 7 days.
List<Json> fillWeek(List<Json> days, {DateTime? now}) {
  final by = {for (final d in days) d.str('date'): d};
  final today = now ?? DateTime.now();
  return [
    for (var i = 6; i >= 0; i--)
      () {
        final day = DateTime(today.year, today.month, today.day).subtract(Duration(days: i));
        final key = '${day.year.toString().padLeft(4, '0')}-${day.month.toString().padLeft(2, '0')}-${day.day.toString().padLeft(2, '0')}';
        return <String, dynamic>{
          'date': key,
          'weekday': day.weekday,
          'earnings': by[key]?.integer('earnings') ?? 0,
          'deliveries': by[key]?.integer('deliveries') ?? 0,
        };
      }(),
  ];
}

/// Seven bars, tap one to read it (moved from the old Rider Mode earnings screen).
class WeekBars extends ConsumerStatefulWidget {
  const WeekBars({super.key, required this.week, required this.currency});
  final List<Json> week;
  final String currency;
  @override
  ConsumerState<WeekBars> createState() => _WeekBarsState();
}

class _WeekBarsState extends ConsumerState<WeekBars> {
  late int _sel = widget.week.lastIndexWhere((d) => d.integer('earnings') > 0).clamp(0, widget.week.length - 1);

  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    final s = ref.s;
    final maxE = widget.week.fold<int>(1, (a, x) => math.max(a, x.integer('earnings')));
    final sel = widget.week[_sel];
    final days = s.locale == 'sw' ? const ['J1', 'J2', 'J3', 'A', 'I', 'J6', 'J7'] : const ['M', 'T', 'W', 'T', 'F', 'S', 'S'];
    return Container(
      padding: const EdgeInsets.fromLTRB(SwSpace.s4, SwSpace.s4, SwSpace.s4, SwSpace.s3),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(SwRadius.md),
        border: Border.all(color: c.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AnimatedSwitcher(
            duration: SwMotion.fast,
            child: Row(
              key: ValueKey(_sel),
              children: [
                Text(formatMoney(sel.integer('earnings'), widget.currency), style: context.type.priceM),
                const SizedBox(width: SwSpace.s2),
                Flexible(
                  child: Text('· ${s('rider.tripCount', {'count': sel.integer('deliveries')})}', style: context.type.caption.copyWith(color: c.muted)),
                ),
              ],
            ),
          ),
          const SizedBox(height: SwSpace.s4),
          SizedBox(
            height: 120,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (var i = 0; i < widget.week.length; i++)
                  Expanded(
                    child: Semantics(
                      button: true,
                      label: '${widget.week[i].str('date')}: ${formatMoney(widget.week[i].integer('earnings'), widget.currency)}',
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () {
                          HapticFeedback.selectionClick();
                          setState(() => _sel = i);
                        },
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            TweenAnimationBuilder<double>(
                              tween: Tween(
                                begin: context.reduceMotion ? widget.week[i].integer('earnings') / maxE : 0,
                                end: widget.week[i].integer('earnings') / maxE,
                              ),
                              duration: Duration(milliseconds: 600 + i * 70),
                              curve: SwMotion.atelier,
                              builder: (_, v, _) => AnimatedContainer(
                                duration: SwMotion.fast,
                                width: 22,
                                height: 4 + 84 * v,
                                decoration: BoxDecoration(
                                  color: i == _sel ? c.accent : (widget.week[i].integer('earnings') > 0 ? c.ink : c.hairline),
                                  borderRadius: const BorderRadius.vertical(top: Radius.circular(6), bottom: Radius.circular(2)),
                                ),
                              ),
                            ),
                            const SizedBox(height: SwSpace.s2),
                            Text(days[(widget.week[i].integer('weekday') - 1) % 7], style: context.type.labelS.copyWith(color: i == _sel ? c.ink : c.muted)),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Balance extends ConsumerWidget {
  const _Balance({required this.balance, required this.currency});
  final Json balance;
  final String currency;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.sw;
    final s = ref.s;
    final earned = balance.integer('earned');
    final paid = balance.integer('paid');
    return Container(
      padding: const EdgeInsets.all(SwSpace.s4),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(SwRadius.md),
        border: Border.all(color: c.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(caps(s('rider.unpaid')), style: context.type.label.copyWith(color: c.accent)),
          const SizedBox(height: SwSpace.s1),
          CountUpMoney(balance.integer('unpaid'), currency: currency, style: context.type.displayS),
          const SizedBox(height: SwSpace.s3),
          ClipRRect(
            borderRadius: BorderRadius.circular(SwRadius.full),
            child: LinearProgressIndicator(
              value: earned == 0 ? 0 : paid / earned,
              minHeight: 4,
              backgroundColor: c.hairline,
              valueColor: AlwaysStoppedAnimation(c.accent),
            ),
          ),
          const SizedBox(height: SwSpace.s2),
          Text(s('rider.unpaidHint'), style: context.type.caption.copyWith(color: c.muted)),
        ],
      ),
    );
  }
}

class _Ratings extends ConsumerWidget {
  const _Ratings({required this.rating, required this.items});
  final Json rating;
  final List<Json> items;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final c = context.sw;
    if (rating.integer('count') == 0) return Text(s('rapp.ratings.none'), style: context.type.bodyS.copyWith(color: c.muted));
    final avg = rating.dbl('average');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(avg.toStringAsFixed(1), style: context.type.displayL),
            const SizedBox(width: SwSpace.s3),
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(children: [for (var i = 1; i <= 5; i++) Icon(Ic.star, size: 16, color: i <= avg.round() ? c.accent : c.hairline)]),
            ),
            const Spacer(),
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(s('rapp.ratings.count', {'count': rating.integer('count')}), style: context.type.caption.copyWith(color: c.muted)),
            ),
          ],
        ),
        for (final r in items.where((x) => x.strN('comment') != null).take(5))
          Container(
            margin: const EdgeInsets.only(top: SwSpace.s2),
            padding: const EdgeInsets.all(SwSpace.s3),
            decoration: BoxDecoration(color: c.ink.withValues(alpha: 0.04), borderRadius: BorderRadius.circular(SwRadius.sm)),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Ic.star, size: 14, color: c.accent),
                const SizedBox(width: 2),
                Text('${r.integer('rating')}', style: context.type.caption.copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(width: SwSpace.s3),
                Expanded(child: Text('“${r.str('comment')}”', style: context.type.bodyS)),
              ],
            ),
          ),
      ],
    );
  }
}

class _PayoutRow extends ConsumerWidget {
  const _PayoutRow({required this.p});
  final Json p;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.sw;
    final s = ref.s;
    final st = p.str('status');
    final (bg, fg, icon) = switch (st) {
      'COMPLETED' => (c.successSoft, c.success, Ic.check),
      'PENDING' => (c.warningSoft, c.warning, Ic.clock),
      _ => (c.dangerSoft, c.danger, Ic.x),
    };
    final when = DateTime.tryParse(p.str('completedAt', p.str('createdAt')))?.toLocal();
    return Padding(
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
                Text(s('rider.payout.$st'), style: context.type.titleS),
                Text(
                  [
                    p.str('method') == 'manual' ? s('rider.payout.manual') : (p.strN('recipient') ?? ''),
                    if (when != null) '${when.day}/${when.month}/${when.year}',
                  ].where((x) => x.isNotEmpty).join(' · '),
                  style: context.type.caption.copyWith(color: c.muted),
                ),
              ],
            ),
          ),
          Text(formatMoney(p.integer('amount'), p.str('currency', 'TZS')), style: context.type.priceS),
        ],
      ),
    );
  }
}
