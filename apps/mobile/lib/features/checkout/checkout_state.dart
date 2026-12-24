import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/core/geo.dart';
import 'package:roj_flutter/core/location.dart';
import '../../state/providers.dart';

enum PointSource { gps, saved, search, map }

/// Where the order goes. Comes from GPS by default, or the place picker — never a form.
class DeliveryPoint {
  const DeliveryPoint(this.point, {this.label, this.area, this.landmark, this.source = PointSource.gps, this.accuracy, this.placeId, this.fix});
  final LatLngD point;
  final String? label, area, landmark, placeId;
  final PointSource source;
  final double? accuracy;

  /// The phone's own reading behind a GPS point (quality report for the order; the pin may move from it).
  final LocFix? fix;

  DeliveryPoint copyWith({String? label, String? area, String? landmark}) =>
      DeliveryPoint(point, label: label ?? this.label, area: area ?? this.area, landmark: landmark ?? this.landmark, source: source, accuracy: accuracy, placeId: placeId, fix: fix);
}

/// How the server judged the GPS fix (`GET /maps/reverse?accuracy=&samples=&mocked=&approximate=&source=`):
/// accurate enough to confirm on its own, or the shopper should check the pin (the drag-the-map sheet with an
/// accuracy ring opens once).
enum LocConfirm { none, auto, pin }

class DeliveryPointState {
  const DeliveryPointState({
    this.point,
    this.permission = LocPermission.unknown,
    this.locating = false,
    this.confirm = LocConfirm.none,
    this.nearSaved,
    this.approximate = false,
    this.landmarkHint,
    this.fromWifi = false,
    this.lastFix,
    this.sawStreetView = false,
  });
  final DeliveryPoint? point;
  final LocPermission permission;
  final bool locating;
  final LocConfirm confirm;

  /// A saved Home/Work within `checkout.savedPlaceNearMeters` of the fix — offered first. May carry
  /// `lastHandover` (where riders actually handed over last time).
  final Json? nearSaved;

  /// Location access is "approximate" only (Android 12+ / iOS 14+): ask for precise, explain why.
  final bool approximate;

  /// "Across the road from Shoppers Plaza" (address descriptors) — pre-fills the landmark note.
  final String? landmarkHint;

  /// The point came from nearby Wi-Fi (Geolocation API), not GPS: it only centres the map.
  final bool fromWifi;

  /// The final refined GPS reading (quality report: how far the shopper moved the pin from it).
  final LocFix? lastFix;

  /// Street View of the pin was shown while confirming (quality report).
  final bool sawStreetView;

  DeliveryPointState copyWith({DeliveryPoint? point, LocPermission? permission, bool? locating, LocConfirm? confirm, Json? nearSaved, bool clearNearSaved = false, bool? approximate, String? landmarkHint, bool? fromWifi}) => DeliveryPointState(
    point: point ?? this.point,
    permission: permission ?? this.permission,
    locating: locating ?? this.locating,
    confirm: confirm ?? this.confirm,
    nearSaved: clearNearSaved ? null : (nearSaved ?? this.nearSaved),
    approximate: approximate ?? this.approximate,
    landmarkHint: landmarkHint ?? this.landmarkHint,
    fromWifi: fromWifi ?? this.fromWifi,
    lastFix: lastFix,
    sawStreetView: sawStreetView,
  );

  /// The location-quality report sent with the order (`locationMeta`, Maps §8).
  Json locationMeta() {
    final p = point;
    final f = lastFix;
    return {
      'source': fromWifi ? 'geolocation' : (p?.source.name ?? 'none'),
      'permission': approximate ? 'approximate' : permission.name,
      'autoConfirmed': confirm == LocConfirm.auto && p?.source == PointSource.gps && f != null && distanceMeters(f.point, p!.point) < 1,
      if (landmarkHint != null) 'landmarkFromDescriptor': p?.landmark == landmarkHint,
      'streetViewShown': sawStreetView,
      if (f != null) ...{
        'accuracy': f.accuracy,
        'confidence': f.confidence.name,
        'samples': f.samples,
        'mocked': f.mocked,
        'approximate': f.approximate,
        'fixLat': f.point.lat,
        'fixLng': f.point.lng,
        if (f.elapsed != null) 'secondsToFix': f.elapsed!.inMilliseconds / 1000,
        if (p != null) 'pinMovedMeters': distanceMeters(f.point, p.point),
      },
    };
  }
}

final deliveryPointProvider = NotifierProvider<DeliveryPointNotifier, DeliveryPointState>(DeliveryPointNotifier.new);

class DeliveryPointNotifier extends Notifier<DeliveryPointState> {
  @override
  DeliveryPointState build() => const DeliveryPointState();

  // Ignore late GPS and Wi-Fi results after a new request or an explicit pin.
  int _revision = 0;
  bool _superseded(int attempt) => !ref.mounted || attempt != _revision;

  LocationService get _loc => ref.read(locationServiceProvider);

  /// Silent start: if permission is already granted, take a fix straight away. Without location access,
  /// start from the shopper's default saved place (if any).
  Future<void> init() async {
    if (state.point != null || state.locating) return;
    final attempt = _revision;
    final p = await _loc.permission();
    if (_superseded(attempt)) return;
    state = DeliveryPointState(permission: p, point: state.point);
    if (p == LocPermission.granted) {
      await locate();
      return;
    }
    try {
      final places = await ref.read(apiProvider).get<Json>('/me/places');
      if (_superseded(attempt)) return;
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
    final attempt = ++_revision;
    final p = await _loc.request();
    if (_superseded(attempt)) return;
    state = DeliveryPointState(permission: p, point: state.point);
    if (p == LocPermission.granted) await locate();
  }

  /// "Turn on" for location services that are switched off (Android: the system dialog; iOS: Settings).
  Future<void> turnOnAndLocate() async {
    if (!await _loc.turnOnServices()) return;
    await requestAndLocate();
  }

  /// Approximate location only: ask for precise once (the shopper has just read why), then locate again.
  /// False when the shopper said no: the caller lets them place the pin instead.
  Future<bool> askPrecise() async {
    if (!await _loc.requestPrecise()) return false;
    await locate();
    return true;
  }

  /// Last known position first (centres the map at once), then refined GPS until
  /// `checkout.locateTargetAccuracyMeters` (15 m) or `locateTimeoutSeconds` (10 s) — see core/location_refiner.dart.
  /// Reverse geocoding labels it and judges it with the fix's confidence (auto-confirm or check the pin), offers a
  /// nearby saved place and a landmark hint. Indoors on Android with a weak fix, nearby Wi-Fi centres the map
  /// instead (approximate: the pin is always checked).
  Future<void> locate() async {
    final attempt = ++_revision;
    final ck = ref.read(configProvider).value?.obj('checkout');
    final config = RefinerConfig.fromCheckout(ck);
    final approximate = await _loc.isApproximate();
    if (_superseded(attempt)) return;
    state = DeliveryPointState(permission: LocPermission.granted, point: state.point, locating: true, approximate: approximate);
    LocFix? last;
    await for (final f in _loc.fixes(config: config)) {
      if (_superseded(attempt)) return;
      last = f;
      final keep = state.point?.source == PointSource.gps;
      state = DeliveryPointState(
        permission: LocPermission.granted,
        point: DeliveryPoint(f.point, accuracy: f.accuracy, fix: f, label: keep ? state.point?.label : null, area: keep ? state.point?.area : null),
        locating: !f.precise,
        approximate: approximate,
      );
      if (f.precise) break;
    }
    if (_superseded(attempt)) return;
    state = DeliveryPointState(permission: LocPermission.granted, point: state.point, approximate: approximate, lastFix: last);
    if ((last == null || (last.accuracy ?? 999) > config.mediumAccuracy) && ck?['geolocationFallback'] != false) {
      if (await _wifiFallback(last, attempt) || _superseded(attempt)) return;
    }
    final pt = state.point;
    if (pt != null) await _label(pt, judge: true);
  }

  /// Wi-Fi positioning when GPS stays weak (indoors). Used only when it beats the GPS reading.
  Future<bool> _wifiFallback(LocFix? gps, int attempt) async {
    final aps = await _loc.nearbyAccessPoints();
    if (_superseded(attempt) || aps.length < 2) return false;
    try {
      final r = await ref.read(apiProvider).post<Json>('/maps/geolocate', {'wifiAccessPoints': [for (final a in aps) a.toJson()]});
      if (_superseded(attempt)) return false;
      final at = LatLngD.fromJson(r);
      final acc = r.dbl('accuracy', 999);
      if (!r.flag('found') || at == null || (gps != null && acc >= (gps.accuracy ?? 999))) return false;
      final pt = DeliveryPoint(at, accuracy: acc);
      state = DeliveryPointState(permission: state.permission, point: pt, approximate: state.approximate, fromWifi: true, lastFix: state.lastFix);
      await _label(pt, judge: true);
      return true;
    } on ApiException {
      return false;
    }
  }

  Future<void> _label(DeliveryPoint pt, {bool judge = false}) async {
    final f = pt.fix ?? state.lastFix;
    final fromWifi = state.fromWifi;
    final attempt = _revision;
    try {
      final r = await ref.read(apiProvider).get<Json>('/maps/reverse', query: {
        'lat': pt.point.lat,
        'lng': pt.point.lng,
        if (judge && pt.accuracy != null) 'accuracy': pt.accuracy!.toStringAsFixed(1),
        if (judge && f != null && !fromWifi) 'samples': f.samples,
        if (judge && (f?.mocked ?? false)) 'mocked': 'true',
        if (judge && (state.approximate || fromWifi)) 'approximate': 'true',
        if (judge && fromWifi) 'source': 'geolocation',
      });
      if (_superseded(attempt) || state.point?.point != pt.point) return;
      final confirm = !judge ? state.confirm : (r.str('confirm') == 'auto' ? LocConfirm.auto : LocConfirm.pin);
      state = state.copyWith(
        point: pt.copyWith(label: r.strN('address'), area: r.strN('area')),
        confirm: confirm,
        nearSaved: judge ? r.obj('nearSaved') : null,
        clearNearSaved: judge && r.obj('nearSaved') == null,
        landmarkHint: r.strN('landmarkHint'),
      );
    } on ApiException {
      // Maps not configured / offline: the map pin is still exact; the label stays generic. Without the server's
      // judgement only a confident fix confirms on its own.
      if (!_superseded(attempt) && judge && state.point?.point == pt.point) {
        final ok = !fromWifi && !state.approximate && f != null && f.confidence != FixConfidence.low;
        state = state.copyWith(confirm: ok ? LocConfirm.auto : LocConfirm.pin);
      }
    }
  }

  /// The pin was checked (confirm-pin sheet) or a place was chosen: no further prompts.
  void confirmed() => state = state.copyWith(confirm: LocConfirm.auto, clearNearSaved: true);

  void set(DeliveryPoint p) {
    _revision++;
    // A place chosen by the shopper (search, saved place, pin) is confirmed by definition.
    // The GPS reading and the hints stay for the quality report (how far the pin moved from the fix).
    state = DeliveryPointState(permission: state.permission, point: p, confirm: p.source == PointSource.gps ? state.confirm : LocConfirm.auto, approximate: state.approximate, landmarkHint: state.landmarkHint, fromWifi: p.source == PointSource.gps && state.fromWifi, lastFix: state.lastFix, sawStreetView: state.sawStreetView);
    if (p.label == null) _label(p);
  }

  void streetViewShown() {
    if (!state.sawStreetView) state = DeliveryPointState(point: state.point, permission: state.permission, locating: state.locating, confirm: state.confirm, nearSaved: state.nearSaved, approximate: state.approximate, landmarkHint: state.landmarkHint, fromWifi: state.fromWifi, lastFix: state.lastFix, sawStreetView: true);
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
  if (ref.watch(deliveryPointProvider.select((s) => s.locating))) return null;
  final p = ref.watch(deliveryPointProvider.select((s) => s.point?.point));
  final option = ref.watch(checkoutChoiceProvider.select((c) => c.optionId));
  final cfg = await ref.watch(checkoutConfigProvider.future);
  if (!ref.mounted || (p == null && !cfg.manualLocation)) return null;
  return ref.read(apiProvider).post<Json>('/checkout/quote', {if (p != null) 'lat': p.lat, if (p != null) 'lng': p.lng, 'deliveryOptionId': ?option});
});

final placesProvider = FutureProvider.autoDispose<Json>((ref) => ref.read(apiProvider).get<Json>('/me/places'));
