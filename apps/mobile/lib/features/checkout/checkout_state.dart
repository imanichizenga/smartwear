import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/core/geo.dart';
import 'package:roj_flutter/core/location.dart';
import '../../state/providers.dart';

enum PointSource { gps, saved, search, map }

/// Where the order goes. Comes from GPS by default, or the place picker — never a form.
class DeliveryPoint {
  const DeliveryPoint(this.point, {this.label, this.area, this.landmark, this.source = PointSource.gps, this.accuracy, this.placeId});
  final LatLngD point;
  final String? label, area, landmark, placeId;
  final PointSource source;
  final double? accuracy;

  DeliveryPoint copyWith({String? label, String? area, String? landmark}) =>
      DeliveryPoint(point, label: label ?? this.label, area: area ?? this.area, landmark: landmark ?? this.landmark, source: source, accuracy: accuracy, placeId: placeId);
}

/// How the server judged the GPS fix (`GET /maps/reverse?accuracy=`): accurate enough to confirm on its own, or
/// the shopper should check the pin (the drag-the-map sheet with an accuracy ring opens once).
enum LocConfirm { none, auto, pin }

class DeliveryPointState {
  const DeliveryPointState({this.point, this.permission = LocPermission.unknown, this.locating = false, this.confirm = LocConfirm.none, this.nearSaved});
  final DeliveryPoint? point;
  final LocPermission permission;
  final bool locating;
  final LocConfirm confirm;

  /// A saved Home/Work within `checkout.savedPlaceNearMeters` of the fix — offered first.
  final Json? nearSaved;

  DeliveryPointState copyWith({DeliveryPoint? point, LocPermission? permission, bool? locating, LocConfirm? confirm, Json? nearSaved, bool clearNearSaved = false}) => DeliveryPointState(
    point: point ?? this.point,
    permission: permission ?? this.permission,
    locating: locating ?? this.locating,
    confirm: confirm ?? this.confirm,
    nearSaved: clearNearSaved ? null : (nearSaved ?? this.nearSaved),
  );
}

final deliveryPointProvider = NotifierProvider<DeliveryPointNotifier, DeliveryPointState>(DeliveryPointNotifier.new);

class DeliveryPointNotifier extends Notifier<DeliveryPointState> {
  @override
  DeliveryPointState build() => const DeliveryPointState();

  LocationService get _loc => ref.read(locationServiceProvider);

  /// Silent start: if permission is already granted, take a fix straight away. Without location access,
  /// start from the shopper's default saved place (if any).
  Future<void> init() async {
    if (state.point != null) return;
    final p = await _loc.permission();
    state = DeliveryPointState(permission: p, point: state.point);
    if (p == LocPermission.granted) {
      await locate();
      return;
    }
    try {
      final places = await ref.read(apiProvider).get<Json>('/me/places');
      Json? d;
      for (final x in places.list('saved')) {
        if (x.flag('isDefault')) {
          d = x;
          break;
        }
      }
      final at = d == null ? null : LatLngD.fromJson(d['location']);
      if (d != null && at != null && state.point == null) {
        state = DeliveryPointState(permission: p, point: DeliveryPoint(at, label: d.str('address'), area: d.strN('area') ?? d.strN('label'), landmark: d.strN('landmarkNote'), source: PointSource.saved));
      }
    } on ApiException {
      // Offline / signed out: the shopper picks a place.
    }
  }

  Future<void> requestAndLocate() async {
    final p = await _loc.request();
    state = DeliveryPointState(permission: p, point: state.point);
    if (p == LocPermission.granted) await locate();
  }

  /// Coarse fix first (instant), refined until `checkout.locateTargetAccuracyMeters` (30 m) or
  /// `locateTimeoutSeconds` (8 s). Labels come from reverse geocoding, which also says whether the fix is good enough
  /// to confirm the address on its own (`autoConfirmAccuracyMeters`, 50 m) and offers a nearby saved place.
  Future<void> locate() async {
    final ck = ref.read(configProvider).value?.obj('checkout') ?? const <String, dynamic>{};
    final target = ck.dbl('locateTargetAccuracyMeters', 30);
    final timeout = Duration(seconds: ck.integer('locateTimeoutSeconds', 8));
    state = DeliveryPointState(permission: LocPermission.granted, point: state.point, locating: true);
    await for (final f in _loc.fixes(targetAccuracy: target, timeout: timeout)) {
      state = DeliveryPointState(permission: LocPermission.granted, point: DeliveryPoint(f.point, accuracy: f.accuracy, label: state.point?.source == PointSource.gps ? state.point?.label : null, area: state.point?.source == PointSource.gps ? state.point?.area : null), locating: !f.precise);
      if (f.precise) break;
    }
    state = DeliveryPointState(permission: LocPermission.granted, point: state.point, locating: false);
    final pt = state.point;
    if (pt != null) await _label(pt, judge: true);
  }

  Future<void> _label(DeliveryPoint pt, {bool judge = false}) async {
    try {
      final r = await ref.read(apiProvider).get<Json>('/maps/reverse', query: {'lat': pt.point.lat, 'lng': pt.point.lng, if (judge && pt.accuracy != null) 'accuracy': pt.accuracy!.toStringAsFixed(1)});
      if (state.point?.point != pt.point) return;
      final confirm = !judge ? state.confirm : (r.str('confirm') == 'auto' ? LocConfirm.auto : LocConfirm.pin);
      state = state.copyWith(point: pt.copyWith(label: r.strN('address'), area: r.strN('area')), confirm: confirm, nearSaved: judge ? r.obj('nearSaved') : null, clearNearSaved: judge && r.obj('nearSaved') == null);
    } on ApiException {
      // Maps not configured / offline: the map pin is still exact; the label stays generic. Without the server's
      // judgement a rough fix still asks for the pin.
      if (judge && state.point?.point == pt.point) state = state.copyWith(confirm: (pt.accuracy ?? 999) <= 50 ? LocConfirm.auto : LocConfirm.pin);
    }
  }

  /// The pin was checked (confirm-pin sheet) or a place was chosen: no further prompts.
  void confirmed() => state = state.copyWith(confirm: LocConfirm.auto, clearNearSaved: true);

  void set(DeliveryPoint p) {
    // A place chosen by the shopper (search, saved place, pin) is confirmed by definition.
    state = DeliveryPointState(permission: state.permission, point: p, confirm: p.source == PointSource.gps ? state.confirm : LocConfirm.auto);
    if (p.label == null) _label(p);
  }

  void setLandmark(String v) {
    final p = state.point;
    if (p != null) state = state.copyWith(point: p.copyWith(landmark: v));
  }
}

class CheckoutChoice {
  const CheckoutChoice({this.optionId, this.method, this.msisdn, this.promo, this.extra = const {}});
  final String? optionId, method, msisdn, promo;
  final Map<String, String> extra;
  CheckoutChoice copyWith({String? optionId, String? method, String? msisdn, String? promo, Map<String, String>? extra}) =>
      CheckoutChoice(optionId: optionId ?? this.optionId, method: method ?? this.method, msisdn: msisdn ?? this.msisdn, promo: promo ?? this.promo, extra: extra ?? this.extra);
}

final checkoutChoiceProvider = NotifierProvider<CheckoutChoiceNotifier, CheckoutChoice>(CheckoutChoiceNotifier.new);

class CheckoutChoiceNotifier extends Notifier<CheckoutChoice> {
  @override
  CheckoutChoice build() => const CheckoutChoice();
  void option(String id) => state = state.copyWith(optionId: id);
  void payment(String method, {String? msisdn}) => state = state.copyWith(method: method, msisdn: msisdn);
  void extra(String k, String v) => state = state.copyWith(extra: {...state.extra, k: v});
}

/* ------------------------------------------------------------------ location mode */

/// The checkout section of the public config, re-read every time checkout opens so an admin switching
/// Automatic ↔ Manual applies to the very next checkout. Falls back to the cached config when offline.
final checkoutConfigProvider = FutureProvider.autoDispose<Json>((ref) async {
  final cached = ref.read(configProvider).value;
  try {
    final fresh = await ref.read(apiProvider).get<Json>('/config/public').timeout(const Duration(milliseconds: 2500));
    ref.read(configProvider.notifier).replace(fresh);
    return fresh.obj('checkout') ?? const {};
  } catch (_) {
    return cached?.obj('checkout') ?? const {};
  }
});

extension CheckoutConfigX on Json {
  bool get manualLocation => str('locationMode', 'automatic') == 'manual';
  Json get manualField => obj('manualDetailFields')?.obj('location') ?? const {};
  Json get notesField => obj('manualDetailFields')?.obj('notes') ?? const {};
}

/// What the shopper typed in manual mode. Not auto-disposed: leaving checkout and coming back (or any
/// rebuild) keeps the text.
class ManualDetails {
  const ManualDetails({this.location = '', this.notes = ''});
  final String location, notes;
}

final manualDetailsProvider = NotifierProvider<ManualDetailsNotifier, ManualDetails>(ManualDetailsNotifier.new);

class ManualDetailsNotifier extends Notifier<ManualDetails> {
  @override
  ManualDetails build() => const ManualDetails();
  void location(String v) => state = ManualDetails(location: v, notes: state.notes);
  void notes(String v) => state = ManualDetails(location: state.location, notes: v);
  void clear() => state = const ManualDetails();
}

/// Server quote for the current point + option. All prices, fees and ETAs come from here.
/// Manual mode quotes with or without coordinates (the server prices it without GPS).
final quoteProvider = FutureProvider.autoDispose<Json?>((ref) async {
  final cfg = await ref.watch(checkoutConfigProvider.future);
  final p = ref.watch(deliveryPointProvider.select((s) => s.point?.point));
  final option = ref.watch(checkoutChoiceProvider.select((c) => c.optionId));
  if (p == null && !cfg.manualLocation) return null;
  return ref.read(apiProvider).post<Json>('/checkout/quote', {if (p != null) 'lat': p.lat, if (p != null) 'lng': p.lng, 'deliveryOptionId': ?option});
});

final placesProvider = FutureProvider.autoDispose<Json>((ref) => ref.read(apiProvider).get<Json>('/me/places'));
