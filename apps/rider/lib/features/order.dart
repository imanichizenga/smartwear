import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:roj_flutter/brand/a_loader.dart';
import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/core/app_providers.dart';
import 'package:roj_flutter/core/geo.dart';
import 'package:roj_flutter/core/maps_urls.dart';
import 'package:roj_flutter/core/money.dart';
import 'package:roj_flutter/core/traffic.dart';
import 'package:roj_flutter/core/upload.dart';
import 'package:roj_flutter/design/theme.dart';
import 'package:roj_flutter/l10n/strings.dart';
import 'package:roj_flutter/core/calls.dart';
import 'package:roj_flutter/ui/call.dart';
import 'package:roj_flutter/ui/kit.dart';
import 'package:roj_flutter/ui/street_view.dart';
import 'package:roj_flutter/ui/sw_map.dart';

import '../state/app_state.dart';
import '../state/rider_state.dart';
import 'navigation.dart';
import 'widgets.dart';

/// Within this distance of the store / customer the rider's dot merges into a blue ring around that marker.
const mergeMeters = 30.0;

/// Takes a photo (camera); overridden in tests.
final photoPickerProvider = Provider<Future<File?> Function()>(
  (ref) => () async {
    final x = await ImagePicker().pickImage(source: ImageSource.camera, maxWidth: 1600, imageQuality: 80);
    return x == null ? null : File(x.path);
  },
);

/// Opens the customer ↔ rider chat for an order.
Future<void> openOrderChat(BuildContext context, WidgetRef ref, Json job) async {
  try {
    final t = await ref.read(apiProvider).post<Json>('/chat/threads', {'kind': 'order', 'orderId': job.str('orderId')});
    if (context.mounted) {
      await context.push('/chat/${t.str('id')}?title=${Uri.encodeComponent(job.obj('customer')?.str('firstName') ?? job.str('orderNumber'))}');
    }
  } on ApiException catch (e) {
    if (context.mounted) showSwToast(context, e.message, error: true);
  }
}

Future<void> dial(String? phone) async {
  if (phone == null || phone.isEmpty) return;
  await launchUrl(Uri(scheme: 'tel', path: phone));
}

/// Turn-by-turn in Google Maps (Apple Maps on iPhone without Google Maps).
Future<bool> navigateTo(LatLngD p, {String? fallbackUrl}) async {
  final ios = !kIsWeb && Platform.isIOS;
  final urls = [
    if (!kIsWeb)
      Uri.parse(ios
          ? 'comgooglemaps://?daddr=${p.lat},${p.lng}&directionsmode=driving'
          : 'google.navigation:q=${p.lat},${p.lng}&mode=d'),
    if (ios)
      Uri.parse('https://maps.apple.com/?daddr=${p.lat},${p.lng}&dirflg=d')
    else
      Uri.tryParse(fallbackUrl ?? '')?.isScheme('https') == true ? Uri.parse(fallbackUrl!) : mapsDirectionsUrl(p.lat, p.lng),
  ];
  for (final url in urls) {
    try {
      if (await launchUrl(url, mode: LaunchMode.externalApplication)) return true;
    } on PlatformException {
      // The native maps app may be missing. Try the browser directions URL next.
    }
  }
  return false;
}

/// The route split at the rider: the part behind them (faded) and the part ahead (solid).
(List<LatLngD>, List<LatLngD>) splitRoute(List<LatLngD> route, LatLngD? here) {
  if (route.length < 2 || here == null) return (const [], route);
  var best = 0;
  var bestD = double.infinity;
  for (var i = 0; i < route.length; i++) {
    final d = distanceMeters(route[i], here);
    if (d < bestD) {
      bestD = d;
      best = i;
    }
  }
  if (best == 0) return (const [], route);
  return ([...route.sublist(0, best + 1)], [here, ...route.sublist(best)]);
}

enum SheetStop { peek, half, full }

/* ================================================================== screen */

class OrderScreen extends ConsumerStatefulWidget {
  const OrderScreen({super.key, required this.jobId});
  final String jobId;
  @override
  ConsumerState<OrderScreen> createState() => _OrderScreenState();
}

class _OrderScreenState extends ConsumerState<OrderScreen> {
  final _sheet = DraggableScrollableController();
  Offset? _down;
  DateTime? _downAt;
  double _extent = 0;

  // Camera: the map frames store, rider and client above the sheet's *settled* snap (peek/half/full), and
  // re-frames on snap, re-route and every ~150 m the rider moves — until the rider pans; then Re-centre.
  int? _stop;
  Timer? _settle;
  bool _following = true;

  /// Maps §6: Google's live traffic layer on the order map (native Google maps only).
  bool _traffic = false;
  int _recentre = 0;
  Object? _fitKey, _frozenFit;

  @override
  void dispose() {
    _settle?.cancel();
    _sheet.dispose();
    super.dispose();
  }

  /// Map space hidden by the sheet at a snap. Full covers almost everything, so it keeps the half frame.
  static double _coveredPx(int stop, double peekPx, double h) => stop == 0 ? peekPx : h * 0.52;

  double _peekPx(BuildContext context) => 90 + 22 * MediaQuery.textScalerOf(context).scale(1) + context.safe.bottom;

  Future<void> _snap(SheetStop stop, double peek) async {
    if (!_sheet.isAttached) return;
    final to = switch (stop) {
      SheetStop.peek => peek,
      SheetStop.half => 0.52,
      SheetStop.full => 0.92,
    };
    await _sheet.animateTo(to, duration: context.reduceMotion ? const Duration(milliseconds: 1) : SwMotion.slow, curve: SwMotion.atelier);
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.s;
    final st = ref.watch(riderProvider).value;
    final live = st?.job(widget.jobId);
    if (live == null) {
      // Not (or no longer) assigned to me: the server copy, read-only (completed / handed back / opened from a push).
      final d = ref.watch(jobDetailProvider(widget.jobId));
      return d.when(
        loading: () => const Scaffold(body: ALoaderBlock()),
        error: (e, _) => Scaffold(
          appBar: AppBar(
            leading: SwIconButton(icon: Ic.arrowLeft, semanticLabel: s('common.back'), onPressed: () => context.canPop() ? context.pop() : context.go('/')),
          ),
          body: Center(
            child: EmptyState(icon: Ic.package, title: s('common.error.title'), body: e is ApiException ? e.message : null),
          ),
        ),
        data: (j) => _build(context, j, null, readOnly: true),
      );
    }
    return _build(context, live, st);
  }

  Widget _build(BuildContext context, Json j, RiderState? st, {bool readOnly = false}) {
    final s = ref.s;
    final c = context.sw;
    final status = j.str('status');
    final here = st?.here;
    final storePt = LatLngD.fromJson(j.obj('store')?['location']);
    final dropPt = LatLngD.fromJson(j.obj('dropoff')?['location']);
    final toStore = const {'ACCEPTED', 'STARTED', 'AT_STORE'}.contains(status);
    final nearStore = here != null && storePt != null && distanceMeters(here, storePt) <= mergeMeters;
    final nearDrop = here != null && dropPt != null && distanceMeters(here, dropPt) <= mergeMeters;
    final route = decodePolyline(j.strN('route'));
    final routes = <SwRoute>[];
    if (status == 'ACCEPTED' || (toStore && route.isEmpty)) {
      if (here != null && storePt != null && !nearStore) routes.add(SwRoute('to-store', [here, storePt], dashed: true, color: c.ink));
    } else if (route.isNotEmpty) {
      final (done, ahead) = splitRoute(route, here);
      if (done.length > 1) routes.add(SwRoute('done', done, faded: true));
      // Maps §4: traffic on the road ahead (amber slow, red jam); indices follow the trimmed polyline.
      routes.add(SwRoute('ahead', ahead, traffic: shiftTraffic(j['routeTraffic'] as List?, route.length - ahead.length)));
    } else if (!toStore && here != null && dropPt != null && !nearDrop) {
      routes.add(SwRoute('to-client', [here, dropPt], dashed: true, color: c.ink));
    }
    final peekPx = _peekPx(context);
    final remembered = ref.read(sheetSnapProvider);
    return Scaffold(
      body: LayoutBuilder(
        builder: (context, box) {
          final h = box.maxHeight;
          final peek = (peekPx / h).clamp(0.08, 0.45);
          final initial = switch (remembered) {
            0 => peek,
            2 => 0.92,
            _ => 0.52,
          };
          final stop = _stop ??= (remembered ?? 1).round();
          final bucket = here == null ? '' : '${(here.lat / 0.0014).round()},${(here.lng / 0.0014).round()}';
          final fitKey = _fitKey = _following ? 'job-${j.str('id')}|$toStore|$stop|${j.strN('route').hashCode}|$bucket|$_recentre' : _frozenFit;
          final shownExtent = _extent == 0 ? initial : _extent;
          return Stack(
            children: [
              Positioned.fill(
                child: Listener(
                  onPointerDown: (e) {
                    _down = e.position;
                    _downAt = DateTime.now();
                  },
                  onPointerMove: (e) {
                    final d = _down;
                    if (_following && d != null && (e.position - d).distance > 12) {
                      setState(() {
                        _frozenFit = _fitKey;
                        _following = false;
                      });
                    }
                  },
                  onPointerUp: (e) {
                    final d = _down;
                    final t = _downAt;
                    if (d != null && t != null && (e.position - d).distance < 10 && DateTime.now().difference(t) < const Duration(milliseconds: 350)) {
                      _snap(SheetStop.peek, peek);
                    }
                  },
                  child: SwMap(
                    key: const ValueKey('order-map'),
                    fitKey: fitKey,
                    // Side padding: the store's name chip hangs ~90 dp either side of its pin; the top clears the
                    // back button; the bottom is the sheet at its settled snap.
                    padding: EdgeInsets.only(top: context.safe.top + 64, bottom: _coveredPx(stop, peekPx, h), left: 72, right: 72),
                    markers: [
                      if (storePt != null) SwMarker('store', PinKind.store, storePt, label: j.obj('store')?.str('name'), chip: true, merged: nearStore),
                      if (dropPt != null) SwMarker('client', PinKind.client, dropPt, merged: nearDrop),
                      if (here != null && !nearStore && !nearDrop)
                        SwMarker('me', PinKind.rider, here, heading: st?.heading, track: route.isEmpty ? null : route),
                    ],
                    routes: routes,
                    traffic: _traffic,
                  ),
                ),
              ),
              // Traffic layer toggle (Google maps only).
              if (satelliteAvailable(ref.watch(configProvider).value?.obj('maps_google')?['provider']?.toString()))
                Positioned(
                  top: context.safe.top + SwSpace.s2,
                  right: SwSpace.s4,
                  child: SwIconButton(
                    key: const ValueKey('traffic-toggle'),
                    icon: Ic.route,
                    semanticLabel: s(_traffic ? 'map.traffic.hide' : 'map.traffic.show'),
                    filled: true,
                    active: _traffic,
                    color: _traffic ? context.sw.accent : null,
                    haptic: true,
                    onPressed: () => setState(() => _traffic = !_traffic),
                  ),
                ),
              // Back
              Positioned(
                top: context.safe.top + SwSpace.s2,
                left: SwSpace.s4,
                child: SwIconButton(
                  icon: Ic.arrowLeft,
                  semanticLabel: s('common.back'),
                  filled: true,
                  onPressed: () => context.canPop() ? context.pop() : context.go('/'),
                ),
              ),
              NotificationListener<DraggableScrollableNotification>(
                onNotification: (n) {
                  final stops = [peek, 0.52, 0.92];
                  var k = 0;
                  for (var i = 1; i < 3; i++) {
                    if ((n.extent - stops[i]).abs() < (n.extent - stops[k]).abs()) k = i;
                  }
                  if (ref.read(sheetSnapProvider) != k) ref.read(sheetSnapProvider.notifier).set(k.toDouble());
                  // Re-frame once the sheet has settled, not on every drag frame.
                  _settle?.cancel();
                  _settle = Timer(const Duration(milliseconds: 220), () {
                    if (mounted && _stop != k) setState(() => _stop = k);
                  });
                  if ((n.extent - _extent).abs() > 0.01) setState(() => _extent = n.extent);
                  return false;
                },
                child: DraggableScrollableSheet(
                  key: const ValueKey('order-sheet'),
                  controller: _sheet,
                  initialChildSize: initial,
                  minChildSize: peek,
                  maxChildSize: 0.92,
                  snap: true,
                  snapSizes: const [0.52],
                  snapAnimationDuration: context.reduceMotion ? const Duration(milliseconds: 1) : null,
                  builder: (context, scroll) => _Sheet(job: j, st: st, scroll: scroll, readOnly: readOnly, onAction: () => _snap(SheetStop.peek, peek)),
                ),
              ),
              // Re-centre after the rider panned the map (hidden while the sheet covers the map).
              if (!_following && shownExtent < 0.7)
                Positioned(
                  right: SwSpace.s4,
                  bottom: shownExtent * h + SwSpace.s3,
                  child: SwIconButton(
                    key: const ValueKey('recentre'),
                    icon: Ic.locateFixed,
                    semanticLabel: s('track.recentre'),
                    filled: true,
                    haptic: true,
                    onPressed: () => setState(() {
                      _following = true;
                      _recentre++;
                    }),
                  ),
                ),
              // "Show details" once the sheet is minimised.
              Positioned(
                left: 0,
                right: 0,
                bottom: peekPx + SwSpace.s3,
                child: IgnorePointer(
                  ignoring: _extent > peek + 0.02 || _extent == 0,
                  child: AnimatedOpacity(
                    opacity: (_extent > 0 && _extent <= peek + 0.02) ? 1 : 0,
                    duration: SwMotion.base,
                    child: Center(
                      child: PressableLink(
                        key: const ValueKey('show-details'),
                        loaderOverlay: false,
                        onTap: () => _snap(SheetStop.half, peek),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: SwSpace.s4, vertical: SwSpace.s2),
                          decoration: BoxDecoration(
                            color: c.ink,
                            borderRadius: BorderRadius.circular(SwRadius.full),
                            boxShadow: [BoxShadow(color: c.ink.withValues(alpha: 0.2), blurRadius: 12)],
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Ic.chevronUp, size: 16, color: c.onInk),
                              const SizedBox(width: SwSpace.s1),
                              Text(s('rapp.order.showDetails'), style: context.type.titleS.copyWith(color: c.onInk)),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(top: context.safe.top + 60, left: SwSpace.s3, right: SwSpace.s3, child: const ArrivalBanner()),
            ],
          );
        },
      ),
    );
  }
}

/* ================================================================== bottom sheet */

class _Sheet extends ConsumerWidget {
  const _Sheet({required this.job, required this.st, required this.scroll, required this.readOnly, required this.onAction});
  final Json job;
  final RiderState? st;
  final ScrollController scroll;
  final bool readOnly;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final c = context.sw;
    final j = job;
    final status = j.str('status');
    final store = j.obj('store') ?? const {};
    final drop = j.obj('dropoff') ?? const {};
    final person = j.obj('customer');
    final cur = j.str('currency', 'TZS');
    final toStore = const {'ACCEPTED', 'STARTED', 'AT_STORE'}.contains(status);
    final here = st?.here;
    final target = LatLngD.fromJson(toStore ? store['location'] : drop['location']);
    final dist = here != null && target != null ? distanceMeters(here, target) : null;
    final eta = j.intN('etaSeconds');
    final name = person?.str('firstName') ?? '';
    final title = switch (status) {
      'ACCEPTED' || 'STARTED' => s('rapp.order.toStore', {'store': store.str('name')}),
      'AT_STORE' => s('rapp.order.atStore', {'store': store.str('name')}),
      'ARRIVED' => s('rapp.order.handOver', {'name': name}),
      'PICKED_UP' || 'EN_ROUTE' => s('rapp.order.toCustomer', {'name': name}),
      _ => s('rapp.status.$status'),
    };
    final items = j.list('items');
    final totals = j.obj('totals') ?? const {};
    final timeline = j.obj('timeline') ?? const {};
    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(SwRadius.lg)),
        boxShadow: [BoxShadow(color: c.ink.withValues(alpha: 0.14), blurRadius: 40, offset: const Offset(0, -8))],
      ),
      child: ListView(
        controller: scroll,
        padding: EdgeInsets.fromLTRB(SwSpace.s5, 0, SwSpace.s5, SwSpace.s8 + context.safe.bottom),
        children: [
          Center(
            child: Container(
              margin: const EdgeInsets.symmetric(vertical: SwSpace.s3),
              width: 36,
              height: 4,
              decoration: BoxDecoration(color: c.hairline, borderRadius: BorderRadius.circular(2)),
            ),
          ),
          // ---- peek: status, ETA, distance, the next step
          Row(
            children: [
              Expanded(
                child: Text(title, style: context.type.titleM, maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
              if (eta != null && eta > 0 && !toStore) ...[
                Text('${(eta / 60).ceil()} ${s('track.min')}', style: context.type.titleS.copyWith(color: c.accent)),
                Text('  ·  ', style: context.type.caption.copyWith(color: c.subtle)),
              ],
              if (dist != null) Text(fmtDistance(dist), style: context.type.caption.copyWith(color: c.muted)),
            ],
          ),
          const SizedBox(height: SwSpace.s3),
          if (!readOnly) JobPrimaryAction(job: j, onDone: onAction) else Align(alignment: Alignment.centerLeft, child: JobStatusChip(status)),
          const SizedBox(height: SwSpace.s4),
          // ---- half: navigate / call / chat, items, money, landmark
          if (!readOnly)
            Row(
              children: [
                Expanded(
                  child: SwButton(
                    key: const ValueKey('navigate'),
                    label: s('rapp.navigate'),
                    icon: Ic.navigation,
                    variant: SwButtonVariant.secondary,
                    onPressed: target == null
                        ? null
                        : () => inAppNavigation(ref) ? context.push('/jobs/${j.str('id')}/navigate') : openExternalNavigation(ref, j, target),
                  ),
                ),
                // The external hand-off stays as a secondary action (and is the fallback when the SDK can't start).
                if (target != null && inAppNavigation(ref)) ...[
                  const SizedBox(width: SwSpace.s2),
                  SwIconButton(
                    key: const ValueKey('open-in-maps'),
                    icon: Ic.externalLink,
                    semanticLabel: s('rapp.nav.openInMaps'),
                    filled: true,
                    onPressed: () => openExternalNavigation(ref, j, target),
                  ),
                ],
                const SizedBox(width: SwSpace.s2),
                SwIconButton(
                  icon: Ic.phone,
                  semanticLabel: toStore ? s('rapp.store') : s('rider.callCustomer'),
                  filled: true,
                  onPressed: () => toStore
                      ? dial(store.strN('phone'))
                      : showCallOptions(context, ref, orderId: j.str('orderId'), to: 'customer', name: person?.str('name') ?? '', phone: person?.strN('phone')),
                ),
                if (!toStore) ...[
                  const SizedBox(width: SwSpace.s2),
                  SwIconButton(icon: Ic.messageCircle, semanticLabel: s('rapp.chat'), filled: true, onPressed: () => openOrderChat(context, ref, j)),
                ],
              ],
            ),
          if (items.isNotEmpty) ...[
            const SizedBox(height: SwSpace.s5),
            SizedBox(
              height: 76,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: items.length,
                separatorBuilder: (_, _) => const SizedBox(width: SwSpace.s2),
                itemBuilder: (_, i) => SizedBox.square(
                  dimension: 76,
                  child: items[i].obj('image') != null
                      ? SwImage(items[i].obj('image'), aspectRatio: 1, radius: SwRadius.sm)
                      : DecoratedBox(
                          decoration: BoxDecoration(color: c.ink.withValues(alpha: 0.05), borderRadius: BorderRadius.circular(SwRadius.sm)),
                          child: Icon(Ic.shirt, color: c.subtle),
                        ),
                ),
              ),
            ),
          ],
          _Section(s('rapp.items')),
          for (final i in items)
            Padding(
              padding: const EdgeInsets.only(bottom: SwSpace.s3),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 28,
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    decoration: BoxDecoration(color: c.ink.withValues(alpha: 0.06), borderRadius: BorderRadius.circular(SwRadius.xs)),
                    child: Text('${i.integer('qty')}×', style: context.type.caption.copyWith(fontWeight: FontWeight.w700)),
                  ),
                  const SizedBox(width: SwSpace.s3),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(i.str('title'), style: context.type.bodyM),
                        if (i.str('options').isNotEmpty) Text(i.str('options'), style: context.type.caption.copyWith(color: c.muted)),
                        if (i.integer('qty') > 1)
                          Text('${i.integer('qty')} × ${formatMoney(i.integer('unitPrice'), cur)}', style: context.type.caption.copyWith(color: c.subtle)),
                      ],
                    ),
                  ),
                  Text(formatMoney(i.integer('lineTotal'), cur), style: context.type.priceS),
                ],
              ),
            ),
          const Hairline(),
          const SizedBox(height: SwSpace.s3),
          _MoneyRow(s('rapp.subtotal'), formatMoney(totals.integer('subtotal'), cur)),
          if (totals.integer('discount') > 0) _MoneyRow(s('rapp.discount'), '− ${formatMoney(totals.integer('discount'), cur)}'),
          _MoneyRow(s('rapp.deliveryFee'), formatMoney(totals.integer('deliveryFee'), cur)),
          _MoneyRow(s('rapp.total'), formatMoney(totals.integer('total'), cur), strong: true),
          const SizedBox(height: SwSpace.s3),
          Row(
            children: [
              Text(s('rapp.payment'), style: context.type.bodyS.copyWith(color: c.muted)),
              const SizedBox(width: SwSpace.s2),
              Expanded(
                child: Text(s('rapp.pay.${j.obj('payment')?.str('method')}'), style: context.type.bodyS, maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
              PaymentBadge(job: j),
            ],
          ),
          // Maps §6: what the drop-off looks like (Street View, when Google has imagery there).
          if (LatLngD.fromJson(drop['location']) case final dp? when !const {'COMPLETED', 'CANCELLED'}.contains(status))
            StreetViewPreview(point: dp, title: s('rapp.streetView.title'), padding: const EdgeInsets.only(top: SwSpace.s4)),
          if (drop.strN('landmark') != null || drop.strN('locationDetails') != null || drop.strN('deliveryNotes') != null) ...[
            _Section(s('rapp.landmark')),
            if (drop.strN('landmark') != null) Text('“${drop.str('landmark')}”', style: context.type.bodyM),
            if (drop.strN('locationDetails') != null) Text(drop.str('locationDetails'), style: context.type.bodyS),
            if (drop.strN('deliveryNotes') != null) Text(drop.str('deliveryNotes'), style: context.type.caption.copyWith(color: c.muted)),
            if (drop['location'] == null)
              Padding(
                padding: const EdgeInsets.only(top: SwSpace.s1),
                child: Text(s('rider.noPinCall'), style: context.type.caption.copyWith(color: c.warning)),
              ),
          ],
          // ---- full: customer, store, timeline
          if (person != null) ...[
            _Section(s('rapp.customer')),
            _InfoRow(
              dot: const PlaceDot(store: false),
              title: person.str('name', name),
              subtitle: [person.strN('maskedPhone'), drop.strN('label')].whereType<String>().join(' · '),
            ),
          ],
          _Section(s('rapp.store')),
          _InfoRow(
            dot: const PlaceDot(store: true),
            title: store.str('name'),
            subtitle: [store.strN('address'), store.strN('phone')].whereType<String>().join(' · '),
          ),
          _Section(s('rapp.timeline')),
          for (final k in const ['accepted', 'started', 'at_store', 'picked_up', 'en_route', 'arrived', 'completed'])
            if (timeline.strN(k) != null) _TimelineRow(label: s('rapp.tl.$k'), at: DateTime.tryParse(timeline.str(k))?.toLocal()),
          if (!readOnly && toStore) ...[
            const SizedBox(height: SwSpace.s6),
            SwButton(label: s('rapp.release.title'), variant: SwButtonVariant.ghost, expand: true, onPressed: () => _release(context, ref, j)),
          ],
        ],
      ),
    );
  }

  Future<void> _release(BuildContext context, WidgetRef ref, Json j) async {
    final reason = await showSwSheet<String>(context, title: ref.s('rapp.release.title'), builder: (_) => const _ReleaseSheet());
    if (reason == null || !context.mounted) return;
    try {
      await ref.read(riderProvider.notifier).release(j.str('id'), reason);
      if (!context.mounted) return;
      showSwToast(context, ref.s('rapp.released'));
      context.canPop() ? context.pop() : context.go('/');
    } on ApiException catch (e) {
      if (context.mounted) showSwToast(context, e.message, error: true);
    }
  }
}

class _Section extends StatelessWidget {
  const _Section(this.title);
  final String title;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: SwSpace.s6, bottom: SwSpace.s3),
    child: Text(caps(title), style: context.type.labelS.copyWith(color: context.sw.muted, letterSpacing: 1.2)),
  );
}

class _MoneyRow extends StatelessWidget {
  const _MoneyRow(this.label, this.value, {this.strong = false});
  final String label, value;
  final bool strong;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      children: [
        Expanded(
          child: Text(label, style: strong ? context.type.titleS : context.type.bodyS.copyWith(color: context.sw.muted)),
        ),
        Text(value, style: strong ? context.type.priceM : context.type.bodyS),
      ],
    ),
  );
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.dot, required this.title, required this.subtitle});
  final Widget dot;
  final String title, subtitle;
  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(padding: const EdgeInsets.only(top: 6), child: dot),
      const SizedBox(width: SwSpace.s3),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: context.type.titleS),
            if (subtitle.isNotEmpty) Text(subtitle, style: context.type.caption.copyWith(color: context.sw.muted)),
          ],
        ),
      ),
    ],
  );
}

class _TimelineRow extends StatelessWidget {
  const _TimelineRow({required this.label, required this.at});
  final String label;
  final DateTime? at;
  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    return Padding(
      padding: const EdgeInsets.only(bottom: SwSpace.s2),
      child: Row(
        children: [
          Icon(Ic.circleCheck, size: 16, color: c.success),
          const SizedBox(width: SwSpace.s3),
          Expanded(child: Text(label, style: context.type.bodyS)),
          if (at != null) Text(hhmm(at!), style: context.type.caption.copyWith(color: c.muted)),
        ],
      ),
    );
  }
}

class _ReleaseSheet extends ConsumerStatefulWidget {
  const _ReleaseSheet();
  @override
  ConsumerState<_ReleaseSheet> createState() => _ReleaseSheetState();
}

class _ReleaseSheetState extends ConsumerState<_ReleaseSheet> {
  String? _reason;
  @override
  Widget build(BuildContext context) {
    final s = ref.s;
    return Padding(
      padding: EdgeInsets.fromLTRB(SwSpace.s5, 0, SwSpace.s5, SwSpace.s6 + context.safe.bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(s('rapp.release.body'), style: context.type.bodyS.copyWith(color: context.sw.muted)),
          const SizedBox(height: SwSpace.s4),
          Wrap(
            spacing: SwSpace.s2,
            runSpacing: SwSpace.s2,
            children: [
              for (final k in const ['vehicle', 'far', 'emergency', 'store', 'other'])
                ChoiceChipSw(label: s('rapp.release.$k'), selected: _reason == k, onTap: () => setState(() => _reason = k)),
            ],
          ),
          const SizedBox(height: SwSpace.s5),
          SwButton(
            label: s('rapp.release.confirm'),
            variant: SwButtonVariant.danger,
            large: true,
            expand: true,
            onPressed: _reason == null ? null : () => Navigator.pop(context, _reason),
          ),
        ],
      ),
    );
  }
}

/* ================================================================== the next step */

class JobPrimaryAction extends ConsumerStatefulWidget {
  const JobPrimaryAction({super.key, required this.job, required this.onDone, this.inNavigation = false});
  final Json job;
  final VoidCallback onDone;

  /// Shown on the in-app navigation card (Maps §5): a new leg re-routes there instead of opening guidance again.
  final bool inNavigation;
  @override
  ConsumerState<JobPrimaryAction> createState() => JobPrimaryActionState();
}

class JobPrimaryActionState extends ConsumerState<JobPrimaryAction> {
  String? _photoId;
  bool _uploading = false;

  Json get j => widget.job;

  Future<void> _step(String step) async {
    try {
      await ref.read(riderProvider.notifier).step(j.str('id'), step, photoId: step == 'PICKED_UP' ? _photoId : null);
      _photoId = null;
    } on ApiException catch (e) {
      if (mounted) showSwToast(context, e.message, error: true);
      return;
    }
    // Maps §5: "Start" guides to the store; "Picked up" to the customer.
    if (mounted && !widget.inNavigation && (step == 'STARTED' || step == 'PICKED_UP') && inAppNavigation(ref)) {
      unawaited(context.push('/jobs/${j.str('id')}/navigate'));
    }
  }

  /// Camera → upload ("proof"). Returns the media id.
  Future<String?> _takePhoto() async {
    final f = await ref.read(photoPickerProvider)();
    if (f == null || !mounted) return null;
    setState(() => _uploading = true);
    try {
      final m = await uploadImage(ref.read(apiProvider), f, purpose: 'proof');
      return m.str('id');
    } on ApiException catch (e) {
      if (mounted) showSwToast(context, e.message, error: true);
      return null;
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  /// PIN → cash → proof photo, then complete.
  Future<void> _complete() async {
    final s = ref.s;
    String? pin;
    if (j.flag('pinRequired')) {
      pin = await showSwSheet<String>(context, title: s('rider.enterPin'), builder: (_) => const PinSheet());
      if (pin == null || !mounted) return;
    }
    final cash = j.flag('cashConfirmRequired');
    if (cash) {
      final amount = formatMoney(j.obj('payment')?.integer('collect') ?? 0, j.str('currency', 'TZS'));
      final ok = await showSwSheet<bool>(
        context,
        title: s('rider.confirmCash.title', {'amount': amount}),
        builder: (_) => CashSheet(amount: amount),
      );
      if (ok != true || !mounted) return;
    }
    String? photo;
    final required = j.flag('photoRequired');
    final want = await showSwSheet<bool>(
      context,
      title: s('rider.proofPhoto'),
      builder: (_) => _PhotoSheet(required: required),
    );
    if (!mounted) return;
    if (want == true) {
      photo = await _takePhoto();
      if (photo == null && required) return;
    } else if (required) {
      return;
    }
    try {
      await ref.read(riderProvider.notifier).step(j.str('id'), 'COMPLETED', pin: pin, cashCollected: cash, photoId: photo);
      if (mounted) context.canPop() ? context.pop() : context.go('/');
    } on ApiException catch (e) {
      if (!mounted) return;
      HapticFeedback.heavyImpact();
      showSwToast(context, e.code == 'pin_invalid' && e.message.isEmpty ? s('rider.pinWrong') : e.message, error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.s;
    final status = j.str('status');
    final rider = ref.watch(riderProvider).value;
    if (status == 'ACCEPTED' && rider?.me.flag('sequentialQueue') == true && rider?.active?.str('id') != j.str('id')) {
      return Text(s('rapp.order.queued'), style: context.type.bodyM);
    }
    return switch (status) {
      'ACCEPTED' => SlideToStart(label: s('rapp.slideToStart'), hint: s('rapp.slideHint'), onSubmit: () => _step('STARTED')),
      'STARTED' => SwButton(label: s('rider.arrivedAtStore'), icon: Ic.store, large: true, expand: true, haptic: true, onPressed: () => _step('AT_STORE')),
      'AT_STORE' => Row(
        children: [
          SwIconButton(
            icon: _photoId != null ? Ic.check : Ic.camera,
            semanticLabel: _photoId != null ? s('rapp.photoAdded') : s('rapp.addPhoto'),
            filled: true,
            active: _photoId != null,
            onPressed: _uploading
                ? null
                : () async {
                    final id = await _takePhoto();
                    if (id != null && mounted) {
                      setState(() => _photoId = id);
                      showSwToast(this.context, s('rapp.photoAdded'));
                    }
                  },
          ),
          const SizedBox(width: SwSpace.s2),
          Expanded(
            child: SwButton(
              label: s('rider.pickedUp'),
              icon: Ic.package,
              large: true,
              expand: true,
              haptic: true,
              pending: _uploading,
              onPressed: () => _step('PICKED_UP'),
            ),
          ),
        ],
      ),
      'PICKED_UP' ||
      'EN_ROUTE' => SwButton(label: s('rapp.iveArrived'), icon: Ic.mapPin, large: true, expand: true, haptic: true, onPressed: () => _step('ARRIVED')),
      'ARRIVED' => SwButton(
        key: const ValueKey('complete'),
        label: s('rider.complete'),
        icon: Ic.keyRound,
        variant: SwButtonVariant.premium,
        large: true,
        expand: true,
        haptic: true,
        pending: _uploading,
        onPressed: _complete,
      ),
      _ => Align(alignment: Alignment.centerLeft, child: JobStatusChip(status)),
    };
  }
}

class _PhotoSheet extends ConsumerWidget {
  const _PhotoSheet({required this.required});
  final bool required;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    return Padding(
      padding: EdgeInsets.fromLTRB(SwSpace.s5, 0, SwSpace.s5, SwSpace.s6 + context.safe.bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (required) Text(s('rapp.photo.required'), style: context.type.bodyS.copyWith(color: context.sw.muted)),
          const SizedBox(height: SwSpace.s4),
          SwButton(label: s('rapp.photo.take'), icon: Ic.camera, large: true, expand: true, onPressed: () => Navigator.pop(context, true)),
          if (!required) ...[
            const SizedBox(height: SwSpace.s2),
            SwButton(
              key: const ValueKey('photo-skip'),
              label: s('rapp.photo.skip'),
              variant: SwButtonVariant.ghost,
              expand: true,
              onPressed: () => Navigator.pop(context, false),
            ),
          ],
        ],
      ),
    );
  }
}

class CashSheet extends ConsumerWidget {
  const CashSheet({super.key, required this.amount});
  final String amount;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    return Padding(
      padding: EdgeInsets.fromLTRB(SwSpace.s5, 0, SwSpace.s5, SwSpace.s6 + context.safe.bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(s('rider.confirmCash.body', {'amount': amount}), style: context.type.bodyS.copyWith(color: context.sw.muted)),
          const SizedBox(height: SwSpace.s5),
          SwButton(
            key: const ValueKey('cash-collected'),
            label: s('rider.cashCollected'),
            icon: Ic.check,
            large: true,
            expand: true,
            haptic: true,
            onPressed: () => Navigator.of(context).pop(true),
          ),
        ],
      ),
    );
  }
}

class PinSheet extends ConsumerStatefulWidget {
  const PinSheet({super.key});
  @override
  ConsumerState<PinSheet> createState() => _PinSheetState();
}

class _PinSheetState extends ConsumerState<PinSheet> {
  final _c = TextEditingController();
  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.s;
    return Padding(
      padding: EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s2, SwSpace.s5, SwSpace.s6 + MediaQuery.viewInsetsOf(context).bottom + context.safe.bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            s('rider.pinHelp'),
            style: context.type.bodyS.copyWith(color: context.sw.muted),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: SwSpace.s5),
          OtpInput(controller: _c, length: 4, onCompleted: (v) => Navigator.of(context).pop(v)),
        ],
      ),
    );
  }
}

/* ================================================================== slide to start */

/// Drag the knob to the end to start a delivery: the track fills gold behind the knob; letting go early springs
/// back. Screen readers get a plain button.
class SlideToStart extends StatefulWidget {
  const SlideToStart({super.key, required this.label, required this.hint, required this.onSubmit});
  final String label, hint;
  final Future<void> Function() onSubmit;
  @override
  State<SlideToStart> createState() => _SlideToStartState();
}

class _SlideToStartState extends State<SlideToStart> with SingleTickerProviderStateMixin {
  late final AnimationController _p = AnimationController(vsync: this, duration: const Duration(milliseconds: 260));
  bool _busy = false;
  double _width = 1;
  static const _h = 60.0, _k = 52.0;

  @override
  void dispose() {
    _p.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    setState(() => _busy = true);
    HapticFeedback.heavyImpact();
    await _p.animateTo(1, duration: const Duration(milliseconds: 120));
    try {
      await widget.onSubmit();
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        _p.animateTo(0, curve: Curves.easeOutBack);
      }
    }
  }

  void _onDrag(DragUpdateDetails d) {
    if (_busy) return;
    final travel = _width - _k - 8;
    _p.value = (_p.value + d.delta.dx / travel).clamp(0, 1);
  }

  void _onEnd(DragEndDetails d) {
    if (_busy) return;
    if (_p.value > 0.85 || (d.primaryVelocity ?? 0) > 900 && _p.value > 0.5) {
      _submit();
    } else {
      _p.animateBack(0, curve: Curves.easeOutBack, duration: context.reduceMotion ? Duration.zero : const Duration(milliseconds: 420));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    return Semantics(
      button: true,
      label: widget.label,
      hint: widget.hint,
      onTap: _submit,
      excludeSemantics: true,
      child: LayoutBuilder(
        builder: (context, box) {
          _width = box.maxWidth;
          final travel = _width - _k - 8;
          return AnimatedBuilder(
            animation: _p,
            builder: (context, _) {
              final x = 4 + travel * _p.value;
              return Container(
                key: const ValueKey('slide-to-start'),
                height: _h,
                decoration: BoxDecoration(color: c.ink, borderRadius: BorderRadius.circular(SwRadius.full)),
                child: Stack(
                  children: [
                    // Gold progress behind the knob.
                    Positioned(
                      left: 0,
                      top: 0,
                      bottom: 0,
                      width: x + _k + 4,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(colors: [c.accent.withValues(alpha: 0.35), c.accent]),
                          borderRadius: BorderRadius.circular(SwRadius.full),
                        ),
                      ),
                    ),
                    Center(
                      child: Opacity(
                        opacity: (1 - _p.value * 1.6).clamp(0, 1),
                        child: Padding(
                          padding: const EdgeInsets.only(left: _k),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(widget.label, style: context.type.titleM.copyWith(color: c.onInk)),
                              const SizedBox(width: SwSpace.s2),
                              Icon(Ic.chevronRight, size: 18, color: c.accent),
                              Icon(Ic.chevronRight, size: 18, color: c.accent.withValues(alpha: 0.5)),
                            ],
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      left: x,
                      top: (_h - _k) / 2,
                      child: GestureDetector(
                        key: const ValueKey('slide-knob'),
                        onHorizontalDragUpdate: _onDrag,
                        onHorizontalDragEnd: _onEnd,
                        child: Container(
                          width: _k,
                          height: _k,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: c.surface,
                            boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.2), blurRadius: 8)],
                          ),
                          child: Center(
                            child: _busy ? const ALoader(size: ALoaderSize.sm) : Icon(Ic.bike, size: 22, color: c.ink),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          );
        },
      ),
    );
  }
}

/* ================================================================== arrival banner */

/// "Order arrived — call +255 7•• ••• 678": shown when the server marks the job ARRIVED (job.arrived) — with a
/// haptic and the assignment sound — until dismissed or the delivery is completed.
class ArrivalBanner extends ConsumerWidget {
  const ArrivalBanner({super.key});

  /// "Call" rings the customer in the app (straight to the dialer when in-app calls are off or fail);
  /// "Phone call" opens the dialer. Both are logged on the order timeline (M7).
  static Future<void> _call(BuildContext context, WidgetRef ref, Json job, {required bool native}) async {
    final person = job.obj('customer');
    final phone = person?.strN('phone');
    try {
      await ref.read(callControllerProvider.notifier).start(orderId: job.str('orderId'), to: 'customer', name: person?.str('name') ?? '', phone: phone, native: native);
    } on ApiException {
      await dial(phone); // the server refused (job just ended…): the number we hold still works
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final c = context.sw;
    final job = ref.watch(arrivalProvider);
    final person = job?.obj('customer');
    final phone = person?.strN('phone');
    return AnimatedSwitcher(
      duration: context.reduceMotion ? Duration.zero : SwMotion.slow,
      transitionBuilder: (ch, a) => SizeTransition(
        sizeFactor: a,
        axisAlignment: -1,
        child: FadeTransition(opacity: a, child: ch),
      ),
      child: job == null
          ? const SizedBox.shrink()
          : Material(
              key: ValueKey('arrival-${job.str('id')}'),
              color: c.ink,
              elevation: 0,
              borderRadius: BorderRadius.circular(SwRadius.md),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(SwSpace.s4, SwSpace.s3, SwSpace.s2, SwSpace.s3),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Icon(Ic.bell, size: 18, color: c.accent),
                        ),
                        const SizedBox(width: SwSpace.s3),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                s('rapp.arrival.title', {'phone': person?.strN('maskedPhone') ?? phone ?? ''}),
                                style: context.type.titleS.copyWith(color: c.onInk),
                              ),
                              Text(
                                s('rapp.arrival.body', {'name': person?.str('firstName') ?? ''}),
                                style: context.type.caption.copyWith(color: c.onInk.withValues(alpha: 0.7)),
                              ),
                            ],
                          ),
                        ),
                        SwIconButton(
                          key: const ValueKey('arrival-close'),
                          icon: Ic.x,
                          semanticLabel: s('rapp.dismiss'),
                          color: c.onInk,
                          size: 36,
                          onPressed: () => ref.read(arrivalProvider.notifier).dismiss(),
                        ),
                      ],
                    ),
                    const SizedBox(height: SwSpace.s2),
                    Wrap(
                      spacing: SwSpace.s2,
                      runSpacing: SwSpace.s2,
                      children: [
                        _BannerAction(key: const ValueKey('arrival-call'), icon: Ic.phone, label: s('rapp.call'), gold: true, onTap: () => _call(context, ref, job, native: false)),
                        _BannerAction(key: const ValueKey('arrival-phone'), icon: Ic.smartphone, label: s('rapp.phoneCall'), onTap: () => _call(context, ref, job, native: true)),
                        _BannerAction(
                          key: const ValueKey('arrival-chat'),
                          icon: Ic.messageCircle,
                          label: s('rapp.chat'),
                          onTap: () => openOrderChat(context, ref, job),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
    );
  }
}

class _BannerAction extends StatelessWidget {
  const _BannerAction({super.key, required this.icon, required this.label, required this.onTap, this.gold = false});
  final IconData icon;
  final String label;
  final FutureOr<void> Function() onTap;
  final bool gold;
  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    return PressableLink(
      loaderOverlay: false,
      onTap: onTap,
      semanticLabel: label,
      child: Container(
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: SwSpace.s4),
        decoration: BoxDecoration(color: gold ? c.accent : c.onInk.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(SwRadius.full)),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: gold ? c.onAccent : c.onInk),
            const SizedBox(width: SwSpace.s2),
            Text(label, style: context.type.titleS.copyWith(color: gold ? c.onAccent : c.onInk)),
          ],
        ),
      ),
    );
  }
}
