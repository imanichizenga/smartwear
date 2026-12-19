import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:roj_flutter/brand/a_loader.dart';
import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/core/geo.dart';
import 'package:roj_flutter/core/location.dart';
import 'package:roj_flutter/core/money.dart';
import 'package:roj_flutter/design/theme.dart';
import 'package:roj_flutter/l10n/strings.dart';
import 'package:roj_flutter/ui/kit.dart';
import 'package:roj_flutter/ui/rows.dart';

import '../state/app_state.dart';
import '../state/rider_state.dart';
import 'battery.dart';
import 'widgets.dart';

/// "always" | "while_in_use" | "denied" | "off" — re-read on resume (the rider may have changed it in Settings).
final locationAccessProvider = FutureProvider.autoDispose<String>((ref) {
  final l = AppLifecycleListener(onResume: ref.invalidateSelf);
  ref.onDispose(l.dispose);
  return ref.read(locationServiceProvider).access();
});

/// Home: who I am and whether I'm online, today's numbers, and every delivery assigned to me.
class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final st = ref.watch(riderProvider);
    return Scaffold(
      body: st.when(
        skipLoadingOnRefresh: true,
        loading: () => ALoaderBlock(message: s('loader.preparing')),
        error: (e, _) => Center(
          child: EmptyState(
            icon: Ic.bike,
            title: s('common.error.title'),
            body: e is ApiException ? (e.isNetwork ? s('common.offlineAction') : e.message) : null,
            action: SwButton(label: s('common.retry'), icon: Ic.refreshCw, onPressed: () => ref.invalidate(riderProvider)),
          ),
        ),
        data: (r) => Stack(
          children: [
            _HomeList(st: r),
            if (r.offer != null) Positioned.fill(child: _OfferOverlay(offer: r.offer!)),
            if (r.justCompleted != null) Positioned.fill(child: _Completed(job: r.justCompleted!)),
          ],
        ),
      ),
    );
  }
}

enum JobSort { all, latest, closest }

bool _pickup(Json job) => const {'ACCEPTED', 'STARTED', 'AT_STORE'}.contains(job.str('status'));

double? nextStopMeters(Json job, LatLngD? here) {
  final point = LatLngD.fromJson(job.obj(_pickup(job) ? 'store' : 'dropoff')?['location']);
  return here == null || point == null ? null : distanceMeters(here, point);
}

List<Json> sortedJobs(List<Json> jobs, JobSort sort, LatLngD? here) {
  if (sort == JobSort.all) return jobs;
  int timestamp(Json j) => (DateTime.tryParse(j.obj('timeline')?.str('accepted') ?? '') ??
      DateTime.tryParse(j.str('createdAt')))?.microsecondsSinceEpoch ?? 0;
  final ranked = [
    for (final (i, job) in jobs.indexed)
      (index: i, job: job, score: sort == JobSort.latest ? -timestamp(job) : nextStopMeters(job, here) ?? double.infinity),
  ];
  ranked.sort((a, b) {
    final cmp = a.score.compareTo(b.score);
    return cmp == 0 ? a.index.compareTo(b.index) : cmp;
  });
  return [for (final row in ranked) row.job];
}

class _HomeList extends ConsumerStatefulWidget {
  const _HomeList({required this.st});
  final RiderState st;

  @override
  ConsumerState<_HomeList> createState() => _HomeListState();
}

class _HomeListState extends ConsumerState<_HomeList> {
  JobSort sort = JobSort.all;

  @override
  Widget build(BuildContext context) {
    final st = widget.st;
    final s = ref.s;
    final access = ref.watch(locationAccessProvider).value;
    final locWarn = (st.online || st.jobs.isNotEmpty) && access != null && access != 'always';
    return SwRefresh(
      edgeOffset: context.safe.top,
      onRefresh: () => ref.read(riderProvider.notifier).refresh(),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(SwSpace.s5, context.safe.top + SwSpace.s4, SwSpace.s5, 120 + context.safe.bottom),
        children: [
          _Header(st: st),
          const SizedBox(height: SwSpace.s5),
          _Today(st: st),
          if (locWarn) ...[const SizedBox(height: SwSpace.s4), _LocationOff(access: access)],
          // M10 §5: battery saving can stop the app on many Android phones; the guide fixes it.
          if (st.online || st.jobs.isNotEmpty) ...[const SizedBox(height: SwSpace.s4), const BatteryCard()],
          if (st.planStops.length > 1) ...[
            SectionHeader(s('rapp.plan.title'), padding: const EdgeInsets.only(top: SwSpace.s8, bottom: SwSpace.s3)),
            PlanStops(stops: st.planStops),
          ],
          SectionHeader(
            s('rapp.assigned'),
            padding: const EdgeInsets.only(top: SwSpace.s8, bottom: SwSpace.s3),
          ),
          if (st.jobs.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: SwSpace.s3),
              child: Wrap(spacing: SwSpace.s2, runSpacing: SwSpace.s2, children: [
                for (final option in JobSort.values)
                  ChoiceChipSw(
                    label: s('rapp.sort.${option.name}'),
                    selected: option == sort,
                    dense: true,
                    onTap: () => setState(() => sort = option),
                  ),
              ]),
            ),
          if (st.jobs.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: SwSpace.s4),
              child: EmptyState(icon: Ic.package, title: s('rapp.empty.title'), body: s('rapp.empty.body')),
            )
          else
            for (final (i, j) in sortedJobs(st.jobs, sort, st.here).indexed)
              Padding(
                padding: const EdgeInsets.only(bottom: SwSpace.s3),
                child: _SlideIn(
                  key: ValueKey('job-${j.str('id')}'),
                  animate: st.fresh.contains(j.str('id')),
                  child: Reveal(
                    index: i,
                    child: JobCard(job: j, here: st.here, fresh: st.fresh.contains(j.str('id'))),
                  ),
                ),
              ),
        ],
      ),
    );
  }
}

/// Maps §4 batching: the best order of the rider's pickups and drop-offs (Route Optimization, or our optimiser),
/// respecting each order's promised time. Tap a stop to open its order.
class PlanStops extends ConsumerWidget {
  const PlanStops({super.key, required this.stops});
  final List<Json> stops;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final c = context.sw;
    return Container(
      key: const ValueKey('plan-stops'),
      padding: const EdgeInsets.symmetric(vertical: SwSpace.s2),
      decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(SwRadius.lg)),
      child: Column(children: [
        for (final (i, st) in stops.indexed)
          PressableLink(
            onTap: () => context.push('/jobs/${st.str('jobId')}'),
            loaderOverlay: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: SwSpace.s4, vertical: SwSpace.s3),
              child: Row(children: [
                Container(
                  width: 28,
                  height: 28,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: st.str('kind') == 'pickup' ? c.mapOffice : c.ink),
                  child: Text('${i + 1}', style: context.type.label.copyWith(color: st.str('kind') == 'pickup' ? Colors.white : c.onInk)),
                ),
                const SizedBox(width: SwSpace.s3),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(s(st.str('kind') == 'pickup' ? 'rapp.plan.pickup' : 'rapp.plan.dropoff', {'number': st.str('number')}), style: context.type.titleS, maxLines: 1, overflow: TextOverflow.ellipsis),
                    Text(st.str('kind') == 'pickup' ? st.str('store') : st.str('area'), style: context.type.caption.copyWith(color: c.muted)),
                  ]),
                ),
                if (DateTime.tryParse(st.str('etaAt')) case final at?) Text(TimeOfDay.fromDateTime(at.toLocal()).format(context), style: context.type.caption.copyWith(color: c.muted)),
              ]),
            ),
          ),
      ]),
    );
  }
}

/* ------------------------------------------------------------------ header + toggle */

class _Header extends ConsumerWidget {
  const _Header({required this.st});
  final RiderState st;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final c = context.sw;
    final r = st.rider;
    final rating = r.dbl('rating');
    return Row(
      children: [
        Avatar(user: {'name': r.str('name'), 'avatar': r['photo']}, size: 52, border: 0),
        const SizedBox(width: SwSpace.s3),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(r.str('name'), style: context.type.titleM, maxLines: 1, overflow: TextOverflow.ellipsis),
              const SizedBox(height: 2),
              Row(
                children: [
                  const RatingStar(size: 13),
                  const SizedBox(width: 3),
                  Flexible(
                    child: Text(
                      r.integer('ratingCount') > 0
                          ? '${rating.toStringAsFixed(1)} · ${s('rapp.ratings.count', {'count': r.integer('ratingCount')})}'
                          : s('rapp.ratings.none'),
                      style: context.type.caption.copyWith(color: c.muted),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(width: SwSpace.s2),
        OnlineToggle(online: st.online),
      ],
    );
  }
}

/// The big Online / Offline switch: a pill with a spring knob, a haptic tick and a gold glow while online.
/// The first time, the background-location disclosure comes first.
class OnlineToggle extends ConsumerStatefulWidget {
  const OnlineToggle({super.key, required this.online});
  final bool online;
  @override
  ConsumerState<OnlineToggle> createState() => _OnlineToggleState();
}

class _OnlineToggleState extends ConsumerState<OnlineToggle> {
  bool _busy = false;

  Future<void> _toggle() async {
    if (_busy) return;
    HapticFeedback.selectionClick();
    final goOnline = !widget.online;
    if (goOnline && !ref.read(disclosureProvider)) {
      final ok = await context.push<bool>('/disclosure');
      if (ok != true || !mounted) return;
    }
    setState(() => _busy = true);
    try {
      final err = await ref.read(riderProvider.notifier).setOnline(goOnline);
      ref.invalidate(locationAccessProvider);
      if (err != null && mounted) showSwToast(context, ref.s(err), error: true, icon: Ic.mapPin);
    } on ApiException catch (e) {
      if (mounted) showSwToast(context, e.isNetwork ? ref.s('common.offlineAction') : e.message, error: true);
    } catch (e) {
      // A plugin or platform error (location, permissions): never a silent switch.
      debugPrint('Online switch failed: $e');
      ref.invalidate(locationAccessProvider);
      if (mounted) showSwToast(context, ref.s('rider.locationNeeded'), error: true, icon: Ic.mapPin);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.s;
    final c = context.sw;
    final on = widget.online;
    final reduce = context.reduceMotion;
    const w = 128.0, h = 52.0, k = 42.0;
    final dur = reduce ? Duration.zero : const Duration(milliseconds: 520);
    return Semantics(
      button: true,
      toggled: on,
      label: on ? s('rapp.online') : s('rapp.offline'),
      hint: on ? s('rapp.onlineHint') : s('rapp.offlineHint'),
      excludeSemantics: true,
      child: GestureDetector(
        onTap: _toggle,
        onHorizontalDragEnd: (d) {
          final v = d.primaryVelocity ?? 0;
          if ((v > 200 && !on) || (v < -200 && on)) _toggle();
        },
        child: AnimatedContainer(
          key: const ValueKey('online-toggle'),
          duration: reduce ? Duration.zero : SwMotion.slow,
          curve: SwMotion.atelier,
          width: w,
          height: h,
          decoration: BoxDecoration(
            color: on ? c.ink : c.surface,
            borderRadius: BorderRadius.circular(SwRadius.full),
            border: Border.all(color: on ? c.accent.withValues(alpha: 0.7) : c.hairline, width: on ? 1.5 : 1),
            boxShadow: [
              if (on) BoxShadow(color: c.accent.withValues(alpha: 0.45), blurRadius: 22, spreadRadius: 1),
              BoxShadow(color: c.ink.withValues(alpha: 0.08), blurRadius: 10, offset: const Offset(0, 3)),
            ],
          ),
          child: Stack(
            children: [
              AnimatedAlign(
                duration: dur,
                curve: on ? Curves.easeOutBack : Curves.easeOutCubic,
                alignment: on ? const Alignment(-0.42, 0) : const Alignment(0.42, 0),
                child: AnimatedSwitcher(
                  duration: reduce ? Duration.zero : SwMotion.base,
                  child: Text(
                    on ? s('rapp.online') : s('rapp.offline'),
                    key: ValueKey(on),
                    style: context.type.titleS.copyWith(color: on ? c.onInk : c.muted),
                  ),
                ),
              ),
              AnimatedAlign(
                duration: dur,
                curve: Curves.easeOutBack,
                alignment: on ? Alignment.centerRight : Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.all((h - k) / 2),
                  child: AnimatedContainer(
                    duration: reduce ? Duration.zero : SwMotion.base,
                    width: k,
                    height: k,
                    decoration: BoxDecoration(shape: BoxShape.circle, color: on ? c.accent : c.ink),
                    child: Center(
                      child: _busy
                          ? ALoader(size: ALoaderSize.sm, color: on ? c.onAccent : c.onInk)
                          : Icon(on ? Ic.zap : Ic.bike, size: 20, color: on ? c.onAccent : c.onInk),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/* ------------------------------------------------------------------ today + warnings */

class _Today extends ConsumerWidget {
  const _Today({required this.st});
  final RiderState st;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final c = context.sw;
    final today = st.rider.obj('today') ?? const {};
    return Container(
      padding: const EdgeInsets.symmetric(vertical: SwSpace.s4),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(SwRadius.md),
        border: Border.all(color: c.hairline),
      ),
      child: Column(
        children: [
          Text(caps(s('rapp.today')), style: context.type.labelS.copyWith(color: c.accent, letterSpacing: 1.4)),
          const SizedBox(height: SwSpace.s3),
          Row(
            children: [
              StatCell(
                label: s('rapp.today.deliveries'),
                value: RollingText('${today.integer('deliveries')}', style: context.type.priceM),
              ),
              Container(width: 1, height: 32, color: c.hairline),
              StatCell(
                label: s('rapp.today.earnings'),
                value: CountUpMoney(today.integer('earnings'), currency: st.currency, style: context.type.priceM),
              ),
              Container(width: 1, height: 32, color: c.hairline),
              StatCell(label: s('rapp.today.distance'), value: Text(fmtDistance(today.integer('distanceMeters')))),
            ],
          ),
        ],
      ),
    );
  }
}

class _LocationOff extends ConsumerWidget {
  const _LocationOff({required this.access});
  final String access;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final c = context.sw;
    final loc = ref.read(locationServiceProvider);
    return Container(
      key: const ValueKey('location-off'),
      padding: const EdgeInsets.all(SwSpace.s4),
      decoration: BoxDecoration(color: c.warningSoft, borderRadius: BorderRadius.circular(SwRadius.md)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Ic.mapPin, size: 20, color: c.warning),
          const SizedBox(width: SwSpace.s3),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(s('rapp.locationOff.title'), style: context.type.titleS),
                const SizedBox(height: 2),
                Text(s('rapp.locationOff.body'), style: context.type.caption.copyWith(color: c.muted)),
                const SizedBox(height: SwSpace.s2),
                PressableLink(
                  loaderOverlay: false,
                  onTap: () async {
                    await loc.fixAccess();
                    ref.invalidate(locationAccessProvider);
                    await ref.read(riderProvider.notifier).recoverTracking();
                  },
                  child: Text(
                    s('rapp.locationOff.cta'),
                    style: context.type.titleS.copyWith(decoration: TextDecoration.underline, decorationColor: c.accent),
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

/* ------------------------------------------------------------------ job card */

/// One delivery assigned to the rider. Tapping opens the order screen.
class JobCard extends ConsumerWidget {
  const JobCard({super.key, required this.job, this.here, this.fresh = false});
  final Json job;
  final LatLngD? here;
  final bool fresh;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final c = context.sw;
    final store = job.obj('store') ?? const {};
    final dist = nextStopMeters(job, here);
    final trip = job['distanceMeters'] as num?;
    final area = job.obj('dropoff')?.strN('area') ?? job.obj('dropoff')?.strN('label') ?? '';
    final total = job.obj('totals')?.integer('total') ?? 0;
    return PressableLink(
      loaderOverlay: false,
      semanticLabel: '${job.str('orderNumber')}, ${store.str('name')}',
      onTap: () {
        ref.read(riderProvider.notifier).markSeen(job.str('id'));
        context.push('/jobs/${job.str('id')}');
      },
      child: AnimatedContainer(
        duration: SwMotion.slow,
        padding: const EdgeInsets.all(SwSpace.s4),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(SwRadius.md),
          border: Border.all(color: fresh ? c.accent : c.hairline, width: fresh ? 1.5 : 1),
          boxShadow: [if (fresh) BoxShadow(color: c.accent.withValues(alpha: 0.25), blurRadius: 18)],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(job.str('orderNumber'), style: context.type.label.copyWith(color: c.muted, letterSpacing: 1)),
                ),
                JobStatusChip(job.str('status')),
              ],
            ),
            const SizedBox(height: SwSpace.s3),
            Row(
              children: [
                const PlaceDot(store: true),
                const SizedBox(width: SwSpace.s3),
                Expanded(
                  child: Text(store.str('name'), style: context.type.titleM),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(left: 4),
              child: Column(
                children: [for (var i = 0; i < 2; i++) Container(margin: const EdgeInsets.symmetric(vertical: 1.5), width: 2, height: 3, color: c.subtle)],
              ),
            ),
            Row(
              children: [
                const PlaceDot(store: false),
                const SizedBox(width: SwSpace.s3),
                Expanded(
                  child: Text(area, style: context.type.bodyM, maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
              ],
            ),
            const SizedBox(height: SwSpace.s2),
            Wrap(spacing: SwSpace.s3, runSpacing: SwSpace.s1, children: [
              Text(
                dist == null
                    ? s('rapp.distanceUnknown')
                    : s(_pickup(job) ? 'rapp.toStore' : 'rapp.toCustomer', {'distance': fmtDistance(dist)}),
                style: context.type.bodyS,
              ),
              if (trip != null && trip > 0)
                Text(s('rider.trip', {'distance': fmtDistance(trip)}), style: context.type.bodyS.copyWith(color: c.muted)),
            ]),
            const SizedBox(height: SwSpace.s4),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                ItemThumbs(items: job.list('items'), size: 36),
                const SizedBox(width: SwSpace.s3),
                // The money side shrinks (never overflows) on a 360 dp phone at 1.3× text.
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(formatMoney(total, job.str('currency', 'TZS')), style: context.type.priceM),
                      ),
                      const SizedBox(height: SwSpace.s1),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerRight,
                        child: PaymentBadge(job: job),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// A delivery that arrived in realtime slides in from the right (plain fade with Reduce Motion).
class _SlideIn extends StatefulWidget {
  const _SlideIn({super.key, required this.animate, required this.child});
  final bool animate;
  final Widget child;
  @override
  State<_SlideIn> createState() => _SlideInState();
}

class _SlideInState extends State<_SlideIn> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 560), value: widget.animate ? 0 : 1);

  @override
  void initState() {
    super.initState();
    if (widget.animate) _c.forward();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (context.reduceMotion) return FadeTransition(opacity: _c, child: widget.child);
    final a = CurvedAnimation(parent: _c, curve: Curves.easeOutBack);
    return AnimatedBuilder(
      animation: a,
      builder: (_, ch) => Transform.translate(
        offset: Offset(60 * (1 - a.value), 0),
        child: Opacity(opacity: _c.value, child: ch),
      ),
      child: widget.child,
    );
  }
}

/* ------------------------------------------------------------------ automatic-dispatch offer */

/// An offer (automatic dispatch): earning, store → area, a countdown ring; Accept / Decline.
class _OfferOverlay extends ConsumerStatefulWidget {
  const _OfferOverlay({required this.offer});
  final Json offer;
  @override
  ConsumerState<_OfferOverlay> createState() => _OfferOverlayState();
}

class _OfferOverlayState extends ConsumerState<_OfferOverlay> with SingleTickerProviderStateMixin {
  late final int _total = math.max(1, widget.offer.integer('timeoutSeconds', 20));
  late final AnimationController _ring = AnimationController(
    vsync: this,
    duration: Duration(seconds: _total),
  )..forward();
  Timer? _buzz;

  @override
  void initState() {
    super.initState();
    _buzz = Timer.periodic(const Duration(seconds: 2), (_) => HapticFeedback.mediumImpact());
    _ring.addStatusListener((st) {
      if (st == AnimationStatus.completed) ref.read(riderProvider.notifier).offerExpired();
    });
  }

  @override
  void dispose() {
    _buzz?.cancel();
    _ring.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.s;
    final c = context.sw;
    final o = widget.offer;
    final store = o.obj('store') ?? const {};
    return Material(
      color: c.overlay,
      child: SafeArea(
        child: Align(
          alignment: Alignment.bottomCenter,
          child: Container(
            margin: const EdgeInsets.all(SwSpace.s3),
            padding: const EdgeInsets.all(SwSpace.s6),
            decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(SwRadius.lg)),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(caps(s('rider.newRequest')), style: context.type.label.copyWith(color: c.accent)),
                            const SizedBox(height: SwSpace.s1),
                            Text(formatMoney(o.integer('earning'), o.str('currency', 'TZS')), style: context.type.displayL),
                            Text(s('rider.estimatedEarning'), style: context.type.caption.copyWith(color: c.muted)),
                          ],
                        ),
                      ),
                      AnimatedBuilder(
                        animation: _ring,
                        builder: (_, _) {
                          final left = (_total * (1 - _ring.value)).ceil();
                          return SizedBox(
                            width: 76,
                            height: 76,
                            child: CustomPaint(
                              painter: _RingPainter(1 - _ring.value, left <= 5 ? c.danger : c.ink, c.hairline),
                              child: Center(
                                child: Text(s('rider.offerExpires', {'seconds': left}), style: context.type.priceM.copyWith(color: left <= 5 ? c.danger : c.ink)),
                              ),
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: SwSpace.s5),
                  Row(
                    children: [
                      const PlaceDot(store: true),
                      const SizedBox(width: SwSpace.s3),
                      Expanded(
                        child: Text(store.str('name'), style: context.type.titleM),
                      ),
                      Text(
                        s('rapp.toStore', {'distance': fmtDistance(o['distanceToStoreMeters'] as num?)}),
                        style: context.type.caption.copyWith(color: c.muted),
                      ),
                    ],
                  ),
                  const SizedBox(height: SwSpace.s2),
                  Row(
                    children: [
                      const PlaceDot(store: false),
                      const SizedBox(width: SwSpace.s3),
                      Expanded(
                        child: Text(o.obj('dropoffArea')?.str('label') ?? '', style: context.type.bodyM, maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      Text(s('rider.trip', {'distance': fmtDistance(o['tripDistanceMeters'] as num?)}), style: context.type.caption.copyWith(color: c.muted)),
                    ],
                  ),
                  const SizedBox(height: SwSpace.s6),
                  Row(
                    children: [
                      Expanded(
                        flex: 2,
                        child: SwButton(
                          label: s('rider.decline'),
                          variant: SwButtonVariant.secondary,
                          large: true,
                          onPressed: () => ref.read(riderProvider.notifier).decline(o.integer('id')),
                        ),
                      ),
                      const SizedBox(width: SwSpace.s3),
                      Expanded(
                        flex: 3,
                        child: SwButton(
                          label: s('rider.accept'),
                          icon: Ic.check,
                          variant: SwButtonVariant.premium,
                          large: true,
                          haptic: true,
                          onPressed: () async {
                            try {
                              await ref.read(riderProvider.notifier).accept(o.integer('id'));
                            } on ApiException catch (e) {
                              if (context.mounted) showSwToast(context, e.message, error: true);
                              ref.read(riderProvider.notifier).offerExpired();
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter(this.t, this.color, this.track);
  final double t;
  final Color color, track;
  @override
  void paint(Canvas canvas, Size size) {
    final r = Rect.fromLTWH(3, 3, size.width - 6, size.height - 6);
    canvas.drawArc(
      r,
      0,
      math.pi * 2,
      false,
      Paint()
        ..color = track
        ..strokeWidth = 4
        ..style = PaintingStyle.stroke,
    );
    canvas.drawArc(
      r,
      -math.pi / 2,
      math.pi * 2 * t,
      false,
      Paint()
        ..color = color
        ..strokeWidth = 4
        ..strokeCap = StrokeCap.round
        ..style = PaintingStyle.stroke,
    );
  }

  @override
  bool shouldRepaint(covariant _RingPainter o) => o.t != t || o.color != color;
}

/* ------------------------------------------------------------------ delivered celebration */

class _Completed extends ConsumerWidget {
  const _Completed({required this.job});
  final Json job;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final c = context.sw;
    return Material(
      color: c.ink,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(SwSpace.s6),
          child: Column(
            children: [
              const Spacer(),
              TweenAnimationBuilder<double>(
                tween: Tween(begin: context.reduceMotion ? 1 : 0, end: 1),
                duration: const Duration(milliseconds: 700),
                curve: Curves.easeOutBack,
                builder: (_, v, ch) => Transform.scale(scale: v, child: ch),
                child: Container(
                  width: 96,
                  height: 96,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: c.accent,
                    boxShadow: [BoxShadow(color: c.accent.withValues(alpha: 0.5), blurRadius: 40)],
                  ),
                  child: Icon(Ic.check, size: 44, color: c.onAccent),
                ),
              ),
              const SizedBox(height: SwSpace.s8),
              Text(s('rider.delivered'), style: context.type.displayL.copyWith(color: c.onInk)),
              const SizedBox(height: SwSpace.s2),
              Text(
                s('rider.deliveredBody', {'amount': formatMoney(job.integer('earning'), job.str('currency', 'TZS'))}),
                style: context.type.bodyM.copyWith(color: c.onInk.withValues(alpha: 0.75)),
                textAlign: TextAlign.center,
              ),
              const Spacer(),
              SwButton(
                label: s('rider.backOnline'),
                variant: SwButtonVariant.premium,
                large: true,
                expand: true,
                onPressed: () => ref.read(riderProvider.notifier).dismissCompleted(),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
