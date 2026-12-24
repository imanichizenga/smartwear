import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:roj_flutter/core/funnel.dart';
import 'package:go_router/go_router.dart';

import 'package:roj_flutter/brand/a_loader.dart';
import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/core/geo.dart';
import 'package:roj_flutter/core/location.dart';
import 'package:roj_flutter/core/money.dart';
import '../../state/providers.dart';
import 'package:roj_flutter/design/theme.dart';
import 'package:roj_flutter/l10n/strings.dart';
import 'package:roj_flutter/ui/kit.dart';
import 'package:roj_flutter/ui/sw_map.dart';
import '../bag/promo.dart';
import 'checkout_state.dart';
import 'place_picker.dart';

/// One screen, no forms: location from GPS (or the picker), contact from the profile, payment
/// from the saved method. Everything priced by the server quote; "Place order" commits it.
class CheckoutScreen extends ConsumerStatefulWidget {
  const CheckoutScreen({super.key});
  @override
  ConsumerState<CheckoutScreen> createState() => _CheckoutScreenState();
}

class _CheckoutScreenState extends ConsumerState<CheckoutScreen> {
  final _idem = 'co-${DateTime.now().microsecondsSinceEpoch}-${math.Random().nextInt(1 << 32)}';
  bool _placing = false;

  /// The confirm-pin sheet opens at most once per checkout, for a rough GPS fix.
  bool _pinPrompted = false;

  Future<void> _promptPin(DeliveryPointState d) async {
    if (_pinPrompted || d.point == null || d.point!.source != PointSource.gps) return;
    _pinPrompted = true;
    final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(fullscreenDialog: true, builder: (_) => SetOnMapScreen(accuracy: d.point!.accuracy, approximate: d.approximate || d.fromWifi)));
    if (ok != true && mounted) ref.read(deliveryPointProvider.notifier).confirmed();
  }

  @override
  void initState() {
    super.initState();
    trackFunnel(ref, 'checkout_opened');
    Future.microtask(() => ref.read(deliveryPointProvider.notifier).init());
  }

  /// Manual-mode validation errors, keyed 'location' / 'notes'.
  Map<String, String> _manualErrors = const {};
  final _manualKey = GlobalKey();

  bool _validateManual(Json cfg) {
    final d = ref.read(manualDetailsProvider);
    final s = ref.s;
    final errors = <String, String>{
      if (cfg.manualField['required'] != false && d.location.trim().isEmpty) 'location': s('checkout.manual.required'),
      if (cfg.notesField['required'] == true && d.notes.trim().isEmpty) 'notes': s('checkout.manual.required'),
    };
    setState(() => _manualErrors = errors);
    if (errors.isNotEmpty) {
      HapticFeedback.heavyImpact();
      final ctx = _manualKey.currentContext;
      if (ctx != null) Scrollable.ensureVisible(ctx, duration: SwMotion.base, curve: SwMotion.atelier, alignment: 0.1);
    }
    return errors.isEmpty;
  }

  Future<void> _place(Json q) async {
    if (_placing) return;
    final s = ref.s;
    final cfg = ref.read(checkoutConfigProvider).value ?? const {};
    final manual = cfg.manualLocation;
    if (manual && !_validateManual(cfg)) return;
    final dp = ref.read(deliveryPointProvider).point;
    if (dp == null && !manual) return;
    final details = ref.read(manualDetailsProvider);
    final choice = ref.read(checkoutChoiceProvider);
    final method = choice.method ?? q.obj('payment')?.obj('default')?.strN('method');
    setState(() => _placing = true);
    try {
      final o = await ref
          .read(apiProvider)
          .post<Json>(
            '/orders',
            {
              if (dp != null) 'lat': dp.point.lat,
              if (dp != null) 'lng': dp.point.lng,
              if (dp?.accuracy != null) 'accuracy': dp!.accuracy,
              'deliveryOptionId': q.strN('selectedOptionId'),
              'expectedTotal': q.obj('cart')?.integer('total'),
              'paymentMethod': method,
              if (choice.msisdn != null) 'msisdn': choice.msisdn,
              if (!manual && dp?.label != null) 'label': dp!.label,
              if (dp?.area != null) 'area': dp!.area,
              if (!manual && dp?.landmark != null) 'landmarkNote': dp!.landmark,
              if (manual) 'locationMode': 'manual',
              if (manual) 'locationDetails': details.location.trim(),
              if (manual) 'deliveryNotes': details.notes.trim(),
              if (choice.extra.isNotEmpty) 'extraFields': choice.extra,
              if (!manual) 'locationMeta': ref.read(deliveryPointProvider).locationMeta(),
            },
            {'Idempotency-Key': _idem},
          );
      HapticFeedback.mediumImpact();
      ref.read(manualDetailsProvider.notifier).clear();
      ref.invalidate(cartProvider);
      ref.invalidate(ordersProvider);
      if (!mounted) return;
      final pay = o.obj('payment');
      if (pay?.str('method') == 'MOBILE_MONEY' && pay?.str('status') != 'PAID') {
        context.go('/orders/${o.str('id')}/pay');
      } else {
        context.go('/orders/${o.str('id')}/track');
      }
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.code == 'total_changed' || e.code == 'checkout_problems') {
        ref.invalidate(quoteProvider);
        showSwToast(context, s('checkout.priceChanged'), error: true);
      } else if (e.details['field'] == 'locationDetails' || e.details['field'] == 'deliveryNotes' || e.details['field'] == 'location') {
        // The admin switched the location mode while this checkout was open: reload it in the new mode.
        ref.invalidate(checkoutConfigProvider);
        showSwToast(context, e.message, error: true);
      } else if (e.isNetwork) {
        showSwToast(context, s('common.offlineAction'), error: true);
      } else {
        showSwToast(context, e.message, error: true);
      }
    } finally {
      if (mounted) setState(() => _placing = false);
    }
  }

  static String? _selectedKind(Json q) {
    final id = q.strN('selectedOptionId');
    for (final o in q.list('options')) {
      if (o.str('id') == id) return o.strN('kind');
    }
    return null;
  }

  /// Everything priced by the quote — the same in both location modes.
  List<Widget> _quoteSections(AsyncValue<Json?> quote, Json? q) {
    final s = ref.s;
    final c = context.sw;
    if (quote.isLoading && q == null) return const [_QuoteSkeleton()];
    if (quote.hasError && q == null) {
      return [LoadError(error: quote.error!, onRetry: () => ref.invalidate(quoteProvider))];
    }
    if (q == null) return const [];
    final nearSaved = ref.watch(deliveryPointProvider.select((d) => d.nearSaved));
    final approximate = ref.watch(deliveryPointProvider.select((d) => d.approximate));
    return [
      if (approximate) _PreciseAsk(onPin: () => _promptPin(ref.read(deliveryPointProvider))),
      if (nearSaved != null) _NearSaved(place: nearSaved),
      if (q.obj('store') != null && q.obj('store')!.strN('coverage') == 'full' && _selectedKind(q) != 'pickup') _StoreCard(store: q.obj('store')!),
      for (final p in q.list('problems')) _Problem(p: p, q: q, currency: q.obj('cart')?.str('currency', 'TZS') ?? 'TZS'),
      _Section(s('checkout.deliveryOption')),
      _OptionCards(q: q),
      const SizedBox(height: SwSpace.s6),
      _Section(s('checkout.payment')),
      _PaymentRow(q: q),
      const SizedBox(height: SwSpace.s6),
      _Section(s('checkout.summary')),
      _Summary(q: q),
      if (q.list('extraFields').isNotEmpty) ...[const SizedBox(height: SwSpace.s6), _ExtraFields(fields: q.list('extraFields'))],
      const SizedBox(height: SwSpace.s5),
      Row(
        children: [
          Icon(Ic.phone, size: 16, color: c.muted),
          const SizedBox(width: SwSpace.s2),
          Expanded(child: Text(s('checkout.contact', {'phone': q.obj('contact')?.str('phone') ?? ''}), style: context.type.caption.copyWith(color: c.muted))),
        ],
      ),
    ];
  }

  /// Manual mode: no map is built or loaded. Detected location (read-only), the two written fields, then the
  /// same priced sections and the place bar.
  Widget _buildManual(Json cfg) {
    final s = ref.s;
    final quote = ref.watch(quoteProvider);
    final q = quote.isLoading || quote.hasError ? null : quote.value;
    return Scaffold(
      appBar: AppBar(
        leading: SwIconButton(icon: Ic.arrowLeft, semanticLabel: s('common.back'), onPressed: () => context.canPop() ? context.pop() : context.go('/bag')),
        title: Text(s('checkout.title'), style: context.type.titleM),
        centerTitle: true,
      ),
      body: Column(children: [
        Expanded(
          child: ListView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s2, SwSpace.s5, SwSpace.s8),
            children: [
              const _DetectedLocationChip(),
              const SizedBox(height: SwSpace.s5),
              KeyedSubtree(key: _manualKey, child: _ManualDetailsForm(cfg: cfg, errors: _manualErrors, onEdited: (k) {
                if (_manualErrors.containsKey(k)) setState(() => _manualErrors = {..._manualErrors}..remove(k));
              })),
              const SizedBox(height: SwSpace.s6),
              ..._quoteSections(quote, q),
            ],
          ),
        ),
        if (q != null) _PlaceBar(q: q, placing: _placing, onPlace: () => _place(q)),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.s;
    final c = context.sw;
    final cfgAsync = ref.watch(checkoutConfigProvider);
    if (!cfgAsync.hasValue) return const _CheckoutSkeleton();
    final cfg = cfgAsync.value!;
    if (cfg.manualLocation) return _buildManual(cfg);
    final dps = ref.watch(deliveryPointProvider);
    // A rough fix: open the confirm-pin sheet once (after this frame, whenever the judgement arrived). With
    // approximate-only permission the precise-location ask comes first; it opens the sheet if the shopper declines.
    if (dps.confirm == LocConfirm.pin && !_pinPrompted && !dps.locating && !dps.approximate) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _promptPin(ref.read(deliveryPointProvider));
      });
    }
    final quote = ref.watch(quoteProvider);
    final q = quote.isLoading || quote.hasError ? null : quote.value;
    final mapH = math.min(360.0, MediaQuery.sizeOf(context).height * 0.42);
    final dest = dps.point?.point;
    final store = LatLngD.fromJson(q?.obj('store')?['location']);
    final route = decodePolyline(q?.obj('route')?.strN('polyline'));

    return Scaffold(
      body: Column(children: [
        Expanded(
          child: CustomScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            slivers: [
              SliverToBoxAdapter(
                child: SizedBox(
                  height: mapH,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (dest != null)
                        SwMap(
                          interactive: false,
                          fitKey: '${dest.lat},${dest.lng},${store?.lat}',
                          padding: const EdgeInsets.fromLTRB(24, 90, 24, 96),
                          markers: [
                            if (store != null) SwMarker('store', PinKind.store, store, label: q?.obj('store')?.str('name')),
                            SwMarker('me', PinKind.client, dest),
                          ],
                          routes: [
                            if (store != null) SwRoute('r', route.isNotEmpty ? route : [store, dest], dashed: route.isEmpty),
                          ],
                        )
                      else
                        _NoLocation(permission: dps.permission, locating: dps.locating),
                      // Soft fade into the sheet below.
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        height: 90,
                        child: IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [c.canvas.withValues(alpha: 0), c.canvas]),
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        top: context.safe.top + SwSpace.s2,
                        left: SwSpace.s4,
                        child: SwIconButton(icon: Ic.arrowLeft, semanticLabel: s('common.back'), filled: true, onPressed: () => context.canPop() ? context.pop() : context.go('/bag')),
                      ),
                      Positioned(
                        top: context.safe.top + SwSpace.s4,
                        left: 0,
                        right: 0,
                        child: IgnorePointer(
                          child: Center(child: Text(s('checkout.title'), style: context.type.titleM)),
                        ),
                      ),
                      if (dest != null)
                        Positioned(
                          left: SwSpace.s4,
                          right: SwSpace.s4,
                          bottom: SwSpace.s2,
                          child: _DeliverToCard(dps: dps),
                        ),
                    ],
                  ),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s4, SwSpace.s5, SwSpace.s8),
                sliver: SliverList.list(children: dest == null ? const [] : _quoteSections(quote, q)),
              ),
            ],
          ),
        ),
        // The place bar sits under the content (not over it), so nothing hides behind it on any phone.
        if (q != null) _PlaceBar(q: q, placing: _placing, onPlace: () => _place(q)),
      ]),
    );
  }
}

/// While the location mode is being read: the shape of the checkout (map band, sections, place bar).
class _CheckoutSkeleton extends StatelessWidget {
  const _CheckoutSkeleton();
  @override
  Widget build(BuildContext context) {
    final mapH = math.min(360.0, MediaQuery.sizeOf(context).height * 0.42);
    return SkeletonLoading(child: Scaffold(
      body: Column(children: [
        SizedBox(height: mapH, child: const Skeleton.expand()),
        // Clipped, not overflowing, on shorter phones (the placeholder sections run under the place bar).
        const Expanded(
          child: SingleChildScrollView(
            physics: NeverScrollableScrollPhysics(),
            padding: EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s5, SwSpace.s5, 0),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [_QuoteSkeleton()]),
          ),
        ),
        Container(
          padding: EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s4, SwSpace.s5, SwSpace.s4 + context.bottomInset),
          decoration: BoxDecoration(color: context.sw.surface, border: Border(top: BorderSide(color: context.sw.hairline))),
          child: const Column(mainAxisSize: MainAxisSize.min, children: [
            Row(children: [SkeletonLine(width: 60, height: 16), Spacer(), SkeletonLine(width: 120, height: 22)]),
            SizedBox(height: SwSpace.s3),
            SkeletonBox(height: 56, radius: SwRadius.full),
          ]),
        ),
      ]),
    ));
  }
}

/// Delivery options, payment row and summary, in their real shapes.
class _QuoteSkeleton extends StatelessWidget {
  const _QuoteSkeleton();
  @override
  Widget build(BuildContext context) {
    return const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SkeletonLine(width: 120, height: 10),
      SizedBox(height: SwSpace.s3),
      SkeletonBox(height: 72, radius: SwRadius.md),
      SizedBox(height: SwSpace.s3),
      SkeletonBox(height: 72, radius: SwRadius.md),
      SizedBox(height: SwSpace.s6),
      SkeletonLine(width: 80, height: 10),
      SizedBox(height: SwSpace.s3),
      SkeletonBox(height: 56, radius: SwRadius.md),
      SizedBox(height: SwSpace.s6),
      SkeletonLine(width: 90, height: 10),
      SizedBox(height: SwSpace.s3),
      Row(children: [SkeletonLine(width: 80), Spacer(), SkeletonLine(width: 70)]),
      SizedBox(height: SwSpace.s2),
      Row(children: [SkeletonLine(width: 64), Spacer(), SkeletonLine(width: 56)]),
    ]);
  }
}

/// Manual mode: the silently detected location, read-only. Manual checkout works without it.
class _DetectedLocationChip extends ConsumerWidget {
  const _DetectedLocationChip();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final c = context.sw;
    final dps = ref.watch(deliveryPointProvider);
    final p = dps.point;
    final loc = ref.read(locationServiceProvider);
    final String title;
    final String? sub;
    String? action;
    Future<void> Function()? onAction;
    if (p != null) {
      title = p.area ?? p.label ?? s('checkout.manual.detected');
      sub = [
        if (p.area != null && p.label != null && p.label != p.area) p.label!,
        if (p.accuracy != null) s('checkout.accuracy', {'meters': p.accuracy!.round()}),
      ].join(' · ');
    } else if (dps.locating) {
      title = s('checkout.manual.detecting');
      sub = null;
    } else {
      title = s('checkout.manual.notDetected');
      switch (dps.permission) {
        case LocPermission.serviceOff:
          sub = s('checkout.manual.serviceOff');
          action = s('checkout.manual.turnOn');
          onAction = () => ref.read(deliveryPointProvider.notifier).turnOnAndLocate();
        case LocPermission.deniedForever:
          sub = s('checkout.manual.deniedForever');
          action = s('checkout.manual.openSettings');
          onAction = loc.openSettings;
        default:
          sub = s('checkout.manual.optional');
          action = s('checkout.manual.useLocation');
          onAction = () => ref.read(deliveryPointProvider.notifier).requestAndLocate();
      }
    }
    return Semantics(
      container: true,
      label: '${s('checkout.manual.detectedLabel')}: $title',
      child: Container(
        padding: const EdgeInsets.fromLTRB(SwSpace.s4, SwSpace.s3, SwSpace.s3, SwSpace.s3),
        decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(SwRadius.md), border: Border.all(color: c.hairline)),
        child: Row(children: [
          if (dps.locating) const ALoader(size: ALoaderSize.xs) else Icon(p != null ? Ic.mapPin : Ic.locateFixed, size: 18, color: p != null ? c.ink : c.muted),
          const SizedBox(width: SwSpace.s3),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(caps(s('checkout.manual.detectedLabel')), style: context.type.labelS.copyWith(color: c.muted)),
              const SizedBox(height: 2),
              Text(title, style: context.type.titleS, maxLines: 1, overflow: TextOverflow.ellipsis),
              if (sub != null && sub.isNotEmpty) Text(sub, style: context.type.caption.copyWith(color: c.muted), maxLines: 2, overflow: TextOverflow.ellipsis),
            ]),
          ),
          if (action != null && onAction != null) SwButton(label: action, variant: SwButtonVariant.ghost, onPressed: onAction),
        ]),
      ),
    );
  }
}

/// The two admin-configured fields (labels in English / Swahili), multi-line with counters. Text lives in
/// [manualDetailsProvider] so it survives rebuilds and leaving/returning to checkout.
class _ManualDetailsForm extends ConsumerStatefulWidget {
  const _ManualDetailsForm({required this.cfg, required this.errors, required this.onEdited});
  final Json cfg;
  final Map<String, String> errors;
  final ValueChanged<String> onEdited;
  @override
  ConsumerState<_ManualDetailsForm> createState() => _ManualDetailsFormState();
}

class _ManualDetailsFormState extends ConsumerState<_ManualDetailsForm> {
  late final TextEditingController _loc;
  late final TextEditingController _notes;
  final _locFocus = FocusNode();
  final _notesFocus = FocusNode();

  @override
  void initState() {
    super.initState();
    final d = ref.read(manualDetailsProvider);
    _loc = TextEditingController(text: d.location);
    _notes = TextEditingController(text: d.notes);
  }

  @override
  void dispose() {
    _loc.dispose();
    _notes.dispose();
    _locFocus.dispose();
    _notesFocus.dispose();
    super.dispose();
  }

  String _t(Json f, String key, String fallback) {
    final sw = ref.watch(localeProvider) == 'sw';
    final v = sw ? (f.strN('${key}Sw') ?? f.strN(key)) : f.strN(key);
    return (v == null || v.isEmpty) ? fallback : v;
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.s;
    final lf = widget.cfg.manualField;
    final nf = widget.cfg.notesField;
    String label(Json f, String fallback) => '${_t(f, 'label', fallback)}${f['required'] == false ? ' ${s('checkout.manual.optionalTag')}' : ''}';
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SwTextField(
        controller: _loc,
        focusNode: _locFocus,
        label: label(lf, s('checkout.manual.location')),
        hint: _t(lf, 'placeholder', ''),
        error: widget.errors['location'],
        minLines: 2,
        maxLines: 4,
        maxLength: lf.integer('maxLength', 300),
        showCounter: true,
        textCapitalization: TextCapitalization.sentences,
        textInputAction: TextInputAction.next,
        onSubmitted: (_) => _notesFocus.requestFocus(),
        onChanged: (v) {
          ref.read(manualDetailsProvider.notifier).location(v);
          widget.onEdited('location');
        },
      ),
      const SizedBox(height: SwSpace.s5),
      SwTextField(
        controller: _notes,
        focusNode: _notesFocus,
        label: label(nf, s('checkout.manual.notes')),
        hint: _t(nf, 'placeholder', ''),
        error: widget.errors['notes'],
        minLines: 2,
        maxLines: 5,
        maxLength: nf.integer('maxLength', 300),
        showCounter: true,
        textCapitalization: TextCapitalization.sentences,
        textInputAction: TextInputAction.done,
        onChanged: (v) {
          ref.read(manualDetailsProvider.notifier).notes(v);
          widget.onEdited('notes');
        },
      ),
    ]);
  }
}

class _Section extends StatelessWidget {
  const _Section(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: SwSpace.s3),
    child: Text(caps(text), style: context.type.label.copyWith(color: context.sw.muted)),
  );
}

/* ------------------------------------------------------------------ location states */

class _NoLocation extends ConsumerWidget {
  const _NoLocation({required this.permission, required this.locating});
  final LocPermission permission;
  final bool locating;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final c = context.sw;
    if (locating || permission == LocPermission.unknown && locating) {
      return ColoredBox(
        color: c.canvas,
        child: ALoaderBlock(message: s('checkout.locating'), size: ALoaderSize.lg),
      );
    }
    return ColoredBox(
      color: c.blush,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(SwSpace.s6, SwSpace.s14, SwSpace.s6, SwSpace.s6),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(shape: BoxShape.circle, color: c.surface),
                child: Icon(Ic.locateFixed, color: c.ink, size: 22),
              ),
              const SizedBox(height: SwSpace.s4),
              Text(s('checkout.locationPermission.title'), style: context.type.displayS),
              const SizedBox(height: SwSpace.s2),
              Text(
                permission == LocPermission.granted
                    ? s('checkout.locating')
                    : (permission == LocPermission.denied || permission == LocPermission.deniedForever || permission == LocPermission.serviceOff)
                    ? s('checkout.locationDenied')
                    : s('checkout.locationPermission.body'),
                style: context.type.bodyS.copyWith(color: c.muted),
              ),
              const SizedBox(height: SwSpace.s5),
              Row(
                children: [
                  SwButton(
                    label: permission == LocPermission.serviceOff ? s('checkout.manual.turnOn') : s('checkout.locationPermission.allow'),
                    icon: Ic.locateFixed,
                    onPressed: () async {
                      if (permission == LocPermission.serviceOff) {
                        await ref.read(deliveryPointProvider.notifier).turnOnAndLocate();
                      } else if (permission == LocPermission.deniedForever) {
                        await ref.read(locationServiceProvider).openSettings();
                      } else {
                        await ref.read(deliveryPointProvider.notifier).requestAndLocate();
                      }
                    },
                  ),
                  const SizedBox(width: SwSpace.s2),
                  SwButton(label: s('checkout.locationPermission.manual'), variant: SwButtonVariant.ghost, onPressed: () => showPlacePicker(context)),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DeliverToCard extends ConsumerWidget {
  const _DeliverToCard({required this.dps});
  final DeliveryPointState dps;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final c = context.sw;
    final p = dps.point!;
    final title = p.area ?? (p.source == PointSource.gps ? s('checkout.currentLocation') : (p.label ?? s('checkout.currentLocation')));
    final auto = p.source == PointSource.gps && dps.confirm == LocConfirm.auto && !dps.locating;
    final sub = [
      if (p.source == PointSource.gps && p.area != null && !auto) s('checkout.currentLocation'),
      if (p.label != null && p.label != title) p.label!,
      if (p.landmark != null) '“${p.landmark}”',
    ].join(' · ');
    return PressableLink(
      onTap: () => showPlacePicker(context),
      semanticLabel: '${s('checkout.deliverTo')} $title. ${s('checkout.edit')}',
      loaderOverlay: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(SwSpace.s4, SwSpace.s3, SwSpace.s3, SwSpace.s3),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(SwRadius.md),
          boxShadow: [BoxShadow(color: c.ink.withValues(alpha: 0.10), blurRadius: 32, offset: const Offset(0, 10))],
        ),
        child: Row(
          children: [
            Container(
              width: 12,
              height: 12,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: c.mapClient,
                border: Border.all(color: c.mapRing, width: 2),
                boxShadow: [BoxShadow(color: c.ink.withValues(alpha: 0.25), blurRadius: 4)],
              ),
            ),
            const SizedBox(width: SwSpace.s3),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(caps(s('checkout.deliverTo')), style: context.type.labelS.copyWith(color: c.muted)),
                  const SizedBox(height: 2),
                  AnimatedSwitcher(
                    duration: SwMotion.base,
                    child: Text(title, key: ValueKey(title), style: context.type.titleM, maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                  if (sub.isNotEmpty)
                    Text(
                      sub,
                      style: context.type.caption.copyWith(color: c.muted),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  if (auto)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Row(children: [
                        Icon(Ic.circleCheck, size: 13, color: c.success),
                        const SizedBox(width: 4),
                        Flexible(child: Text(s('checkout.autoConfirmed'), style: context.type.caption.copyWith(color: c.success), maxLines: 1, overflow: TextOverflow.ellipsis)),
                      ]),
                    )
                  else if (dps.locating || (p.accuracy != null && p.accuracy! > 40))
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Row(
                        children: [
                          if (dps.locating) ...[const ALoader(size: ALoaderSize.xs), const SizedBox(width: 6)],
                          Text(dps.locating ? s('checkout.locating') : s('checkout.accuracy', {'meters': p.accuracy!.round()}), style: context.type.caption.copyWith(color: c.warning)),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            Text(
              s('checkout.edit'),
              style: context.type.titleS.copyWith(decoration: TextDecoration.underline, decorationColor: c.hairline),
            ),
          ],
        ),
      ),
    );
  }
}

class _Problem extends ConsumerWidget {
  const _Problem({required this.p, required this.q, this.currency = 'TZS'});
  final Json p, q;
  final String currency;

  /// Known reasons get a clear, translated sentence; anything else shows the server's message.
  String _text(BuildContext context) {
    final s = context.s;
    return switch (p.str('reason')) {
      'min_order' => s('checkout.problem.minOrder', {'amount': formatMoney(p.integer('minOrderAmount'), currency)}),
      'no_delivery_option' => s('checkout.problem.notServed'),
      'outside_service_area' => s('checkout.problem.outsideArea'),
      'busy' => s('checkout.problem.busy'),
      'out_of_range' => s('checkout.problem.outOfRange', {'store': p.obj('nearestStore')?.str('name') ?? '', 'km': _km(p.obj('nearestStore')?.integer('radiusMeters') ?? 0)}),
      'partial_stock' => s('checkout.problem.partialStock', {'store': p.obj('store')?.str('name') ?? '', 'items': p.list('missingTitles').map((e) => '$e').join(', ')}),
      _ => p.str('message', s('common.error.body')),
    };
  }

  static String _km(int m) => (m / 1000).toStringAsFixed(m % 1000 == 0 ? 0 : 1);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.sw;
    final s = ref.s;
    final reason = p.str('reason');
    final delivery = reason == 'out_of_range' || reason == 'partial_stock' || reason == 'outside_service_area';
    // Not blocking = the shopper already moved to pickup; the note stays, quietly.
    final blocking = p['blocking'] != false;
    String? pickupId;
    for (final o in q.list('options')) {
      if (o.str('kind') == 'pickup' && o.flag('available')) pickupId = o.str('id');
    }
    return Container(
      margin: const EdgeInsets.only(bottom: SwSpace.s4),
      padding: const EdgeInsets.all(SwSpace.s4),
      decoration: BoxDecoration(color: blocking ? c.warningSoft : c.surface, borderRadius: BorderRadius.circular(SwRadius.md)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(blocking ? Ic.circleAlert : Ic.info, size: 18, color: blocking ? c.warning : c.muted),
            const SizedBox(width: SwSpace.s3),
            Expanded(child: Text(_text(context), style: context.type.bodyS)),
          ],
        ),
        if (delivery && blocking) ...[
          const SizedBox(height: SwSpace.s3),
          Wrap(spacing: SwSpace.s2, runSpacing: SwSpace.s2, children: [
            if (pickupId != null) SwButton(label: s('checkout.choosePickup'), icon: Ic.store, variant: SwButtonVariant.secondary, onPressed: () => ref.read(checkoutChoiceProvider.notifier).option(pickupId!)),
            if (reason == 'out_of_range' || reason == 'outside_service_area') SwButton(label: s('checkout.changeAddress'), variant: SwButtonVariant.ghost, onPressed: () => showPlacePicker(context)),
            if (reason == 'outside_service_area' && q.obj('deliverTo') != null) _NotifyMe(to: q.obj('deliverTo')!),
          ]),
        ],
        // Pickup already chosen: the waitlist offer stays.
        if (reason == 'outside_service_area' && !blocking && q.obj('deliverTo') != null) ...[const SizedBox(height: SwSpace.s2), _NotifyMe(to: q.obj('deliverTo')!)],
      ]),
    );
  }
}

/// M10 §6 — outside the soft-launch zones: one tap leaves the account's number on the area waitlist.
class _NotifyMe extends ConsumerStatefulWidget {
  const _NotifyMe({required this.to});
  final Json to;
  @override
  ConsumerState<_NotifyMe> createState() => _NotifyMeState();
}

class _NotifyMeState extends ConsumerState<_NotifyMe> {
  bool _done = false;

  Future<void> _send() async {
    try {
      await ref.read(apiProvider).post<Json>('/launch/notify', {'lat': widget.to['lat'], 'lng': widget.to['lng'], 'locale': ref.read(localeProvider)});
      if (!mounted) return;
      setState(() => _done = true);
    } on ApiException catch (e) {
      if (mounted) showSwToast(context, e.message, error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.s;
    if (_done) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: SwSpace.s2),
        child: Row(mainAxisSize: MainAxisSize.min, children: [Icon(Ic.circleCheck, size: 16, color: context.sw.success), const SizedBox(width: SwSpace.s2), Flexible(child: Text(s('checkout.notify.done'), style: context.type.caption))]),
      );
    }
    return SwButton(key: const ValueKey('notify-me'), label: s('checkout.notify.cta'), icon: Ic.bell, variant: SwButtonVariant.ghost, onPressed: _send);
  }
}

/// "Delivering from Room Of Jeans · Masaki — 2.4 km away · arrives in 35–50 min": the nearest store that has
/// everything and delivers here, with a gold store dot like on the map.
class _StoreCard extends ConsumerWidget {
  const _StoreCard({required this.store});
  final Json store;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final c = context.sw;
    final m = store.integer('distanceMeters', store.integer('straightMeters'));
    final bits = [
      if (m > 0) s('checkout.storeDistance', {'km': (m / 1000).toStringAsFixed(1)}),
      if (store['etaMinMinutes'] != null) s('checkout.storeEta', {'min': store.integer('etaMinMinutes'), 'max': store.integer('etaMaxMinutes')}),
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: SwSpace.s5),
      child: Semantics(
        container: true,
        child: Row(children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(shape: BoxShape.circle, color: c.mapOffice, border: Border.all(color: c.mapRing, width: 2.5), boxShadow: [BoxShadow(color: c.ink.withValues(alpha: 0.2), blurRadius: 6, offset: const Offset(0, 2))]),
            child: const Icon(Ic.store, size: 14, color: Colors.white),
          ),
          const SizedBox(width: SwSpace.s3),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(s('checkout.deliveringFrom', {'store': store.str('name')}), style: context.type.titleS, maxLines: 2, overflow: TextOverflow.ellipsis),
              if (bits.isNotEmpty) Text(bits.join(' · '), style: context.type.caption.copyWith(color: c.muted)),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// A saved Home/Work right next to the GPS fix: one tap uses it (its pin and landmark are known to be right).
class _NearSaved extends ConsumerWidget {
  const _NearSaved({required this.place});
  final Json place;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final c = context.sw;
    final kind = place.str('kind');
    final label = kind == 'home' ? s('places.home') : kind == 'work' ? s('places.work') : place.str('label', place.str('address'));
    final hasHandover = place.obj('lastHandover') != null;
    final card = Padding(
      padding: EdgeInsets.only(bottom: hasHandover ? SwSpace.s2 : SwSpace.s4),
      child: PressableLink(
        haptic: true,
        loaderOverlay: false,
        semanticLabel: s('checkout.useSaved', {'label': label, 'meters': place.integer('distanceMeters')}),
        onTap: () {
          final at = LatLngD.fromJson(place['location']);
          if (at == null) return;
          ref.read(deliveryPointProvider.notifier).set(DeliveryPoint(at, label: place.str('address'), area: place.strN('area') ?? label, landmark: place.strN('landmarkNote'), source: PointSource.saved));
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: SwSpace.s4, vertical: SwSpace.s3),
          decoration: BoxDecoration(color: c.accentSoft, borderRadius: BorderRadius.circular(SwRadius.md)),
          child: Row(children: [
            Icon(kind == 'home' ? Ic.house : kind == 'work' ? Ic.briefcase : Ic.bookmark, size: 18, color: c.ink),
            const SizedBox(width: SwSpace.s3),
            Expanded(child: Text(s('checkout.useSaved', {'label': label, 'meters': place.integer('distanceMeters')}), style: context.type.titleS)),
            Icon(Ic.chevronRight, size: 18, color: c.muted),
          ]),
        ),
      ),
    );
    final handover = place.obj('lastHandover');
    final handoverAt = handover == null ? null : LatLngD.fromJson(handover['location']);
    if (handover == null || handoverAt == null) return card;
    // Where riders actually met the shopper last time (gate round the back, the shop downstairs).
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      card,
      Padding(
        padding: const EdgeInsets.only(bottom: SwSpace.s4),
        child: PressableLink(
          haptic: true,
          loaderOverlay: false,
          semanticLabel: s('checkout.useHandover', {'meters': handover.integer('metersFromPin')}),
          onTap: () => ref.read(deliveryPointProvider.notifier).set(DeliveryPoint(handoverAt, label: place.str('address'), area: place.strN('area') ?? label, landmark: place.strN('landmarkNote'), source: PointSource.saved)),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: SwSpace.s4, vertical: SwSpace.s3),
            decoration: BoxDecoration(border: Border.all(color: c.hairline), borderRadius: BorderRadius.circular(SwRadius.md)),
            child: Row(children: [
              Icon(Ic.navigation, size: 18, color: c.ink),
              const SizedBox(width: SwSpace.s3),
              Expanded(child: Text(s('checkout.useHandover', {'meters': handover.integer('metersFromPin')}), style: context.type.bodyS)),
              Icon(Ic.chevronRight, size: 18, color: c.muted),
            ]),
          ),
        ),
      ),
    ]);
  }
}

/// Approximate location only (Android 12+ "Approximate" / iOS "Precise: Off"): say why precise matters, once.
class _PreciseAsk extends ConsumerWidget {
  const _PreciseAsk({required this.onPin});
  final VoidCallback onPin;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final c = context.sw;
    return Padding(
      padding: const EdgeInsets.only(bottom: SwSpace.s4),
      child: Container(
        padding: const EdgeInsets.all(SwSpace.s4),
        decoration: BoxDecoration(color: c.warningSoft, borderRadius: BorderRadius.circular(SwRadius.md)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(Ic.locateFixed, size: 18, color: c.ink),
            const SizedBox(width: SwSpace.s2),
            Expanded(child: Text(s('checkout.precise.title'), style: context.type.titleS)),
          ]),
          const SizedBox(height: SwSpace.s1),
          Text(s('checkout.precise.body'), style: context.type.bodyS.copyWith(color: c.muted)),
          const SizedBox(height: SwSpace.s3),
          Wrap(spacing: SwSpace.s2, runSpacing: SwSpace.s2, children: [
            SwButton(
              label: s('checkout.precise.cta'),
              variant: SwButtonVariant.secondary,
              onPressed: () async {
                if (!await ref.read(deliveryPointProvider.notifier).askPrecise()) onPin();
              },
            ),
            SwButton(label: s('checkout.precise.pin'), variant: SwButtonVariant.ghost, onPressed: onPin),
          ]),
        ]),
      ),
    );
  }
}

/* ------------------------------------------------------------------ delivery options */

class _OptionCards extends ConsumerWidget {
  const _OptionCards({required this.q});
  final Json q;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final c = context.sw;
    final cur = q.obj('cart')?.str('currency', 'TZS') ?? 'TZS';
    final selected = q.strN('selectedOptionId');
    return Column(
      children: [
        for (final (i, o) in q.list('options').indexed)
          Reveal(
            index: i,
            child: Padding(
              padding: const EdgeInsets.only(bottom: SwSpace.s2),
              child: PressableLink(
                onTap: o.flag('available') ? () => ref.read(checkoutChoiceProvider.notifier).option(o.str('id')) : null,
                loaderOverlay: false,
                haptic: true,
                semanticLabel: o.str('name'),
                child: AnimatedContainer(
                  duration: SwMotion.base,
                  curve: SwMotion.atelier,
                  padding: const EdgeInsets.all(SwSpace.s4),
                  decoration: BoxDecoration(
                    color: selected == o.str('id') ? c.surface : c.surface.withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(SwRadius.md),
                    border: Border.all(color: selected == o.str('id') ? c.ink : c.hairline, width: selected == o.str('id') ? 1.5 : 1),
                  ),
                  child: Opacity(
                    opacity: o.flag('available') ? 1 : 0.45,
                    child: Row(
                      children: [
                        Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(color: selected == o.str('id') ? c.ink : c.ink.withValues(alpha: 0.05), borderRadius: BorderRadius.circular(SwRadius.sm)),
                          child: Icon(
                            o.str('kind') == 'pickup'
                                ? Ic.store
                                : o.str('kind') == 'express'
                                ? Ic.zap
                                : Ic.bike,
                            size: 20,
                            color: selected == o.str('id') ? c.onInk : c.ink,
                          ),
                        ),
                        const SizedBox(width: SwSpace.s4),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(o.str('name'), style: context.type.titleM),
                              const SizedBox(height: 2),
                              Text(
                                !o.flag('available')
                                    ? s('checkout.notServiceable')
                                    : o.str('kind') == 'pickup'
                                    ? s('checkout.pickupAt', {'store': o.obj('store')?.str('name') ?? ''})
                                    : s('checkout.minutes', {'min': o.integer('etaMinMinutes'), 'max': o.integer('etaMaxMinutes')}),
                                style: context.type.caption.copyWith(color: c.muted),
                              ),
                            ],
                          ),
                        ),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(o.integer('fee') == 0 ? s('checkout.free') : formatMoney(o.integer('fee'), cur), style: context.type.priceS),
                            if (o.flag('freeDelivery') && o.integer('feeBeforeFree') > 0)
                              Text(
                                formatMoney(o.integer('feeBeforeFree'), cur),
                                style: context.type.caption.copyWith(color: c.subtle, decoration: TextDecoration.lineThrough),
                              ),
                          ],
                        ),
                        const SizedBox(width: SwSpace.s3),
                        AnimatedScale(
                          scale: selected == o.str('id') ? 1 : 0,
                          duration: SwMotion.base,
                          curve: Curves.easeOutBack,
                          child: Container(
                            width: 22,
                            height: 22,
                            decoration: BoxDecoration(shape: BoxShape.circle, color: c.accent),
                            child: Icon(Ic.check, size: 14, color: c.onAccent),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        if (q.strN('arrivesBy') != null)
          Padding(
            padding: const EdgeInsets.only(top: SwSpace.s1),
            child: Row(
              children: [
                Icon(Ic.clock, size: 14, color: c.muted),
                const SizedBox(width: SwSpace.s2),
                Text(s('checkout.arrivesBy', {'time': _hm(q.str('arrivesBy'))}), style: context.type.caption.copyWith(color: c.muted)),
                if (q.obj('store') != null) ...[
                  Text(' · ', style: context.type.caption.copyWith(color: c.muted)),
                  Flexible(
                    child: Text(
                      s('checkout.fromStore', {'store': q.obj('store')!.str('name')}),
                      style: context.type.caption.copyWith(color: c.muted),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }

  static String _hm(String iso) {
    final d = DateTime.tryParse(iso)?.toLocal();
    if (d == null) return '';
    return '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  }
}

/* ------------------------------------------------------------------ payment */

class _PaymentRow extends ConsumerWidget {
  const _PaymentRow({required this.q});
  final Json q;

  static IconData icon(String m) => m == 'MOBILE_MONEY'
      ? Ic.smartphone
      : m == 'CARD'
      ? Ic.creditCard
      : Ic.banknote;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final c = context.sw;
    final pay = q.obj('payment') ?? const {};
    final choice = ref.watch(checkoutChoiceProvider);
    final method = choice.method ?? pay.obj('default')?.strN('method') ?? 'CASH_ON_DELIVERY';
    final saved = pay.list('saved').where((m) => m.str('method') == method).firstOrNull;
    final number = choice.msisdn ?? saved?.strN('msisdn') ?? q.obj('contact')?.strN('phone');
    return PressableLink(
      onTap: () => _pick(context, ref, pay, method, number),
      loaderOverlay: false,
      semanticLabel: '${s('checkout.payment')}: ${s('payment.$method')}',
      child: Container(
        padding: const EdgeInsets.all(SwSpace.s4),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(SwRadius.md),
          border: Border.all(color: c.hairline),
        ),
        child: Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(color: c.accentSoft, borderRadius: BorderRadius.circular(SwRadius.sm)),
              child: Icon(icon(method), size: 20, color: c.ink),
            ),
            const SizedBox(width: SwSpace.s4),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(s('payment.$method'), style: context.type.titleM),
                  Text(
                    method == 'MOBILE_MONEY'
                        ? (number ?? s('pay.networks'))
                        : method == 'CASH_ON_DELIVERY'
                        ? s('pay.cashBody')
                        : '',
                    style: context.type.caption.copyWith(color: c.muted),
                  ),
                ],
              ),
            ),
            Icon(Ic.chevronRight, size: 18, color: c.muted),
          ],
        ),
      ),
    );
  }

  Future<void> _pick(BuildContext context, WidgetRef ref, Json pay, String current, String? number) async {
    final s = ref.s;
    await showSwSheet<void>(
      context,
      title: s('checkout.paymentSheet'),
      builder: (ctx) => _PaymentSheet(available: pay.list('available'), current: current, number: number),
    );
  }
}

class _PaymentSheet extends ConsumerStatefulWidget {
  const _PaymentSheet({required this.available, required this.current, this.number});
  final List<Json> available;
  final String current;
  final String? number;
  @override
  ConsumerState<_PaymentSheet> createState() => _PaymentSheetState();
}

class _PaymentSheetState extends ConsumerState<_PaymentSheet> {
  late String _m = widget.current;
  late final _num = TextEditingController(text: widget.number?.replaceFirst('+255', '') ?? '');

  @override
  void dispose() {
    _num.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.s;
    final c = context.sw;
    return Padding(
      padding: EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s2, SwSpace.s5, SwSpace.s5 + MediaQuery.viewInsetsOf(context).bottom + context.safe.bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final a in widget.available)
            Padding(
              padding: const EdgeInsets.only(bottom: SwSpace.s2),
              child: PressableLink(
                onTap: () => setState(() => _m = a.str('method')),
                loaderOverlay: false,
                haptic: true,
                child: AnimatedContainer(
                  duration: SwMotion.base,
                  padding: const EdgeInsets.all(SwSpace.s4),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(SwRadius.md),
                    border: Border.all(color: _m == a.str('method') ? c.ink : c.hairline, width: _m == a.str('method') ? 1.5 : 1),
                  ),
                  child: Row(
                    children: [
                      Icon(_PaymentRow.icon(a.str('method')), size: 22, color: c.ink),
                      const SizedBox(width: SwSpace.s4),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(s('payment.${a.str('method')}'), style: context.type.titleM),
                            if (a.str('method') == 'MOBILE_MONEY') Text(s('pay.networks'), style: context.type.caption.copyWith(color: c.muted)),
                          ],
                        ),
                      ),
                      AnimatedOpacity(
                        opacity: _m == a.str('method') ? 1 : 0,
                        duration: SwMotion.fast,
                        child: Icon(Ic.circleCheck, color: c.ink, size: 22),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          AnimatedSize(
            duration: SwMotion.base,
            curve: SwMotion.atelier,
            child: _m == 'MOBILE_MONEY'
                ? Padding(
                    padding: const EdgeInsets.only(top: SwSpace.s3),
                    child: SwTextField(
                      controller: _num,
                      label: s('pay.number'),
                      prefix: Text('+255 ', style: context.type.bodyM),
                      keyboardType: TextInputType.phone,
                      hint: '712 345 678',
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(10)],
                    ),
                  )
                : const SizedBox(width: double.infinity),
          ),
          const SizedBox(height: SwSpace.s5),
          SwButton(
            label: s('common.done'),
            large: true,
            expand: true,
            onPressed: () {
              final digits = _num.text.replaceFirst(RegExp('^0'), '');
              ref.read(checkoutChoiceProvider.notifier).payment(_m, msisdn: _m == 'MOBILE_MONEY' && digits.length >= 9 ? '+255$digits' : null);
              Navigator.of(context).pop();
            },
          ),
        ],
      ),
    );
  }
}

/* ------------------------------------------------------------------ summary & extras */

class _Summary extends ConsumerWidget {
  const _Summary({required this.q});
  final Json q;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final c = context.sw;
    final cart = q.obj('cart') ?? const {};
    final cur = cart.str('currency', 'TZS');
    final items = cart.list('items');
    Widget row(String k, String v, {Color? color}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(
            child: Text(k, style: context.type.bodyS.copyWith(color: c.muted)),
          ),
          Text(v, style: context.type.bodyS.copyWith(color: color ?? c.ink)),
        ],
      ),
    );
    return Container(
      padding: const EdgeInsets.all(SwSpace.s4),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(SwRadius.md),
        border: Border.all(color: c.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 70,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: items.length,
              separatorBuilder: (_, _) => const SizedBox(width: SwSpace.s2),
              itemBuilder: (_, i) => Stack(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(SwRadius.xs),
                    child: SizedBox(width: 56, height: 70, child: SwImage(items[i].obj('image'), aspectRatio: null)),
                  ),
                  if (items[i].integer('qty') > 1)
                    Positioned(
                      right: 3,
                      bottom: 3,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                        decoration: BoxDecoration(color: c.ink, borderRadius: BorderRadius.circular(SwRadius.xs)),
                        child: Text('×${items[i].integer('qty')}', style: context.type.labelS.copyWith(color: c.onInk)),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: SwSpace.s3),
          row(s('checkout.subtotal'), formatMoney(cart.integer('subtotal'), cur)),
          if (appliedPromo(cart) case final p?)
            PromoAppliedLine(promo: p, discount: cart.integer('discount'), currency: cur, onChanged: () => ref.invalidate(quoteProvider))
          else if (cart.integer('discount') > 0)
            row(s('checkout.discount'), '−${formatMoney(cart.integer('discount'), cur)}', color: c.success),
          row(s('checkout.deliveryFee'), cart.integer('deliveryFee') == 0 ? s('checkout.free') : formatMoney(cart.integer('deliveryFee'), cur)),
          if (cart.integer('savings') > 0) row(s('bag.savings', {'amount': ''}).trim(), formatMoney(cart.integer('savings'), cur), color: c.success),
          if (promoCodeEntry(ref) == 'checkout' && appliedPromo(cart) == null) CheckoutPromoEntry(onApplied: () => ref.invalidate(quoteProvider)),
        ],
      ),
    );
  }
}

class _ExtraFields extends ConsumerWidget {
  const _ExtraFields({required this.fields});
  final List<Json> fields;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: Text(s('checkout.extraFields'), style: context.type.titleS),
        children: [
          for (final f in fields)
            Padding(
              padding: const EdgeInsets.only(bottom: SwSpace.s3),
              child: SwTextField(label: f.str('label', f.str('key')), hint: f.strN('placeholder'), onChanged: (v) => ref.read(checkoutChoiceProvider.notifier).extra(f.str('key'), v)),
            ),
        ],
      ),
    );
  }
}

/* ------------------------------------------------------------------ place bar */

class _PlaceBar extends ConsumerWidget {
  const _PlaceBar({required this.q, required this.placing, required this.onPlace});
  final Json q;
  final bool placing;
  final Future<void> Function() onPlace;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final c = context.sw;
    final cart = q.obj('cart') ?? const {};
    final can = q.flag('canPlace') || (q.list('problems').isEmpty && q.strN('selectedOptionId') != null && !q.flag('requiresPhone'));
    return Container(
      padding: EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s4, SwSpace.s5, SwSpace.s4 + context.bottomInset),
      decoration: BoxDecoration(
        color: c.surface,
        border: Border(top: BorderSide(color: c.hairline)),
        boxShadow: [BoxShadow(color: c.ink.withValues(alpha: 0.06), blurRadius: 24, offset: const Offset(0, -6))],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Text(s('checkout.total'), style: context.type.titleM),
              const Spacer(),
              CountUpMoney(cart.integer('total'), currency: cart.str('currency', 'TZS'), style: context.type.priceL),
            ],
          ),
          if (q.flag('requiresPhone'))
            Padding(
              padding: const EdgeInsets.only(top: SwSpace.s2),
              child: Text(s('checkout.phoneRequired'), style: context.type.caption.copyWith(color: c.warning)),
            ),
          const SizedBox(height: SwSpace.s3),
          if (q.flag('slideToConfirm'))
            SlideToConfirm(label: s('checkout.slideToConfirm'), enabled: can && !placing, busy: placing, onConfirmed: onPlace)
          else
            SwButton(label: s('checkout.placeOrder'), icon: Ic.check, large: true, expand: true, haptic: true, pending: placing, onPressed: can ? onPlace : null),
        ],
      ),
    );
  }
}

/// Optional "slide to confirm" (checkout.slideToConfirm): drag the A-mark knob to the end.
class SlideToConfirm extends StatefulWidget {
  const SlideToConfirm({super.key, required this.label, required this.onConfirmed, this.enabled = true, this.busy = false});
  final String label;
  final Future<void> Function() onConfirmed;
  final bool enabled, busy;
  @override
  State<SlideToConfirm> createState() => _SlideToConfirmState();
}

class _SlideToConfirmState extends State<SlideToConfirm> with SingleTickerProviderStateMixin {
  double _x = 0;
  late final AnimationController _back = AnimationController(vsync: this, duration: SwMotion.slow)..addListener(() => setState(() => _x = _x * (1 - _back.value)));

  @override
  void dispose() {
    _back.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    return LayoutBuilder(
      builder: (context, box) {
        const knob = 52.0;
        final max = box.maxWidth - knob - 8;
        final t = max <= 0 ? 0.0 : (_x / max).clamp(0.0, 1.0);
        return Opacity(
          opacity: widget.enabled || widget.busy ? 1 : 0.45,
          child: Container(
            height: 60,
            decoration: BoxDecoration(color: c.ink, borderRadius: BorderRadius.circular(SwRadius.full)),
            child: Stack(
              alignment: Alignment.centerLeft,
              children: [
                Center(
                  child: Opacity(
                    opacity: 1 - t,
                    child: Text(widget.label, style: context.type.titleS.copyWith(color: c.onInk)),
                  ),
                ),
                Positioned(
                  left: 4 + _x,
                  child: GestureDetector(
                    onHorizontalDragUpdate: widget.enabled ? (d) => setState(() => _x = (_x + d.delta.dx).clamp(0, max)) : null,
                    onHorizontalDragEnd: widget.enabled
                        ? (_) async {
                            if (t > 0.86) {
                              setState(() => _x = max);
                              HapticFeedback.mediumImpact();
                              await widget.onConfirmed();
                              if (mounted) _back.forward(from: 0);
                            } else {
                              _back.forward(from: 0);
                            }
                          }
                        : null,
                    child: Container(
                      width: knob,
                      height: knob,
                      decoration: BoxDecoration(shape: BoxShape.circle, color: c.accent),
                      child: Center(
                        child: widget.busy ? ALoader(size: ALoaderSize.sm, color: c.onAccent) : Icon(Ic.arrowRight, color: c.onAccent, size: 22),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
