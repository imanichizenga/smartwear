import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:roj_flutter/brand/a_loader.dart';
import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/core/geo.dart';
import 'package:roj_flutter/core/location.dart';
import 'package:roj_flutter/design/theme.dart';
import 'package:roj_flutter/l10n/strings.dart';
import 'package:roj_flutter/ui/kit.dart';
import 'package:roj_flutter/ui/sw_map.dart';
import '../../state/providers.dart';
import 'checkout_state.dart';

String _session() {
  final r = math.Random.secure();
  return List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
}

/// "Where to?" (Maps §3) — one search box over `GET /maps/search`, ranked by the server: direct hits (pasted
/// coordinates, Plus Codes, Google Maps / WhatsApp location links), saved places, where riders actually met you,
/// recent addresses, Google predictions, then a "Search for “…”" row resolved by Text Search. 150 ms debounce;
/// out-of-date answers are dropped; long-press a Google result to preview it (prefetches Place Details with the
/// same session token, so the pick is instant and still one billed session). Returns true when a point was set.
Future<bool> showPlacePicker(BuildContext context) async {
  final r = await showSwSheet<bool>(context, expand: true, builder: (_) => const _PlaceSearch());
  return r == true;
}

/// Debounce for search-as-you-type (Maps §3).
const searchDebounce = Duration(milliseconds: 150);

class _PlaceSearch extends ConsumerStatefulWidget {
  const _PlaceSearch();
  @override
  ConsumerState<_PlaceSearch> createState() => _PlaceSearchState();
}

class _PlaceSearchState extends ConsumerState<_PlaceSearch> {
  final _q = TextEditingController();
  String _session0 = _session();
  Timer? _debounce;
  List<Json> _results = const [];

  /// Text Search results for the query row (replace the list until the text changes).
  List<Json>? _textResults;
  String? _attribution;
  bool _loading = false;
  String? _error;
  int _seq = 0;

  /// Place Details already fetched this session (long-press preview), by place ID.
  final Map<String, Future<Json>> _details = {};
  String? _preview;

  @override
  void dispose() {
    _debounce?.cancel();
    _q.dispose();
    super.dispose();
  }

  void _onChanged(String v) {
    _debounce?.cancel();
    _seq++; // whatever is in flight is now stale
    setState(() { _textResults = null; _preview = null; });
    if (v.trim().length < 2) {
      setState(() { _results = const []; _loading = false; _error = null; });
      return;
    }
    _debounce = Timer(searchDebounce, () => _search(v.trim()));
  }

  LatLngD? get _here => ref.read(deliveryPointProvider).point?.point;

  Future<void> _search(String text) async {
    final n = ++_seq;
    setState(() => _loading = true);
    try {
      final r = await ref.read(apiProvider).get<Json>('/maps/search', query: {'q': text, 'session': _session0, 'lat': _here?.lat, 'lng': _here?.lng});
      if (mounted && n == _seq) setState(() { _results = r.list('items'); _attribution = r.strN('attribution'); _error = null; });
    } on ApiException catch (e) {
      if (mounted && n == _seq) setState(() => _error = e.code == 'not_configured' ? ref.s('checkout.setOnMap') : e.message);
    } finally {
      if (mounted && n == _seq) setState(() => _loading = false);
    }
  }

  Future<void> _textSearch(String text) async {
    final n = ++_seq;
    setState(() => _loading = true);
    try {
      final r = await ref.read(apiProvider).get<Json>('/maps/textsearch', query: {'q': text, 'lat': _here?.lat, 'lng': _here?.lng});
      if (mounted && n == _seq) setState(() { _textResults = r.list('items'); _attribution = r.strN('attribution') ?? _attribution; _error = null; });
    } on ApiException catch (e) {
      if (mounted && n == _seq) setState(() => _error = e.message);
    } finally {
      if (mounted && n == _seq) setState(() => _loading = false);
    }
  }

  Future<Json> _detailsOf(String placeId) => _details.putIfAbsent(placeId, () => ref.read(apiProvider).get<Json>('/maps/places/$placeId', query: {'session': _session0}));

  void _prefetch(Json item) {
    final id = item.strN('placeId');
    if (id == null || item['location'] != null) return;
    HapticFeedback.selectionClick();
    setState(() => _preview = _preview == id ? null : id);
    unawaited(_detailsOf(id).catchError((_) => <String, dynamic>{}));
  }

  void _set(DeliveryPoint p) {
    ref.read(deliveryPointProvider.notifier).set(p);
    HapticFeedback.selectionClick();
    _session0 = _session(); // a pick ends the search session
    if (mounted) Navigator.of(context).pop(true);
  }

  Future<void> _pick(Json item) async {
    final kind = item.str('kind');
    if (item.flag('outsideTanzania')) return;
    if (kind == 'query') return _textSearch(item.str('primary'));
    final loc = LatLngD.fromJson(item['location']);
    if (loc != null) {
      final saved = kind == 'saved' || kind == 'recent' || kind == 'handover';
      final label = saved ? (item.strN('secondary') ?? item.str('primary')) : _directLabel(item);
      return _set(DeliveryPoint(loc, label: label, area: item.strN('area') ?? (saved ? item.strN('primary') : item.strN('primary')), landmark: item.strN('landmarkNote'), source: saved ? PointSource.saved : PointSource.search, placeId: item.strN('placeId')));
    }
    final d = await _detailsOf(item.str('placeId'));
    final entrances = d.list('entrances');
    // A big place (a mall, a hospital): the preferred entrance is where the rider should stop, not the centre.
    final p = entrances.isNotEmpty ? LatLngD(entrances.first.dbl('lat'), entrances.first.dbl('lng')) : LatLngD.fromJson(d['location']) ?? LatLngD(d.dbl('lat'), d.dbl('lng'));
    _set(DeliveryPoint(p, label: d.strN('address') ?? item.strN('secondary') ?? item.str('primary'), area: d.strN('name') ?? d.strN('area') ?? item.strN('primary'), landmark: d.strN('landmarkHint'), source: PointSource.search, placeId: item.strN('placeId')));
  }

  String _directLabel(Json item) => switch (item.str('kind')) {
        'coordinates' => '${ref.s('checkout.search.coordinates')} ${item.str('primary')}',
        'link' => ref.s('checkout.search.sharedLocation'),
        _ => [item.str('primary'), item.str('secondary')].where((x) => x.isNotEmpty).join(' '),
      };

  void _pickSaved(Json p) {
    ref.read(deliveryPointProvider.notifier).set(DeliveryPoint(LatLngD.fromJson(p['location'])!, label: p.str('address'), area: p.strN('area') ?? p.strN('label'), landmark: p.strN('landmarkNote'), source: PointSource.saved));
    HapticFeedback.selectionClick();
    Navigator.of(context).pop(true);
  }

  Future<void> _setOnMap() async {
    final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(fullscreenDialog: true, builder: (_) => const SetOnMapScreen()));
    if (ok == true && mounted) Navigator.of(context).pop(true);
  }

  Widget _resultRow(Json r) {
    final s = ref.s;
    final kind = r.str('kind');
    final dist = r['distanceMeters'] is num ? fmtDistance(r['distanceMeters'] as num) : null;
    IconData icon = Ic.mapPin;
    String? title, subtitle = [r.str('secondary'), ?dist].where((x) => x.isNotEmpty).join(' · ');
    switch (kind) {
      case 'saved':
        icon = r.str('placeKind') == 'home' ? Ic.house : r.str('placeKind') == 'work' ? Ic.briefcase : Ic.bookmark;
        title = r.str('placeKind') == 'home' && r.str('primary') == 'Home' ? s('places.home') : r.str('placeKind') == 'work' && r.str('primary') == 'Work' ? s('places.work') : r.str('primary');
      case 'handover':
        icon = Ic.bookmarkCheck;
        title = r.str('primary');
        subtitle = s('checkout.search.handover');
      case 'recent':
        icon = Ic.history;
      case 'query':
        return _Row(key: const ValueKey('query-row'), icon: Ic.search, title: s('checkout.search.for', {'q': r.str('primary')}), subtitle: s('checkout.search.forHint'), onTap: () => _pick(r));
      case 'coordinates' || 'link' || 'plus_code':
        icon = Ic.crosshair;
        title = kind == 'plus_code' ? r.str('primary') : _directLabel(r);
        subtitle = r.flag('outsideTanzania')
            ? s('checkout.search.outside')
            : [kind == 'plus_code' ? s('checkout.search.plusCode') : null, if (kind != 'coordinates') '${(r['location'] as Map)['lat']}, ${(r['location'] as Map)['lng']}'].whereType<String>().join(' · ');
    }
    final id = r.strN('placeId');
    return Column(mainAxisSize: MainAxisSize.min, children: [
      _Row(
        icon: icon,
        title: title,
        titleSpan: title == null ? _highlight(context, r.str('primary'), r.list('matches')) : null,
        subtitle: subtitle,
        dimmed: r.flag('outsideTanzania'),
        onTap: () => _pick(r),
        onLongPress: kind == 'place' ? () => _prefetch(r) : null,
      ),
      if (kind == 'place' && id != null && _preview == id) _PlacePreview(details: _detailsOf(id), onPick: () => _pick(r)),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.s;
    final c = context.sw;
    final places = ref.watch(placesProvider).value;
    final saved = places?.list('saved') ?? const <Json>[];
    final recent = places?.list('recent') ?? const <Json>[];
    final searching = _q.text.trim().length >= 2;
    final rows = _textResults ?? _results;
    final empty = searching && !_loading && _error == null && rows.where((r) => r.str('kind') != 'query').isEmpty && _debounce?.isActive != true;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s5, SwSpace.s5, SwSpace.s3),
          child: Text(s('checkout.deliverTo'), style: context.type.displayS),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: SwSpace.s5),
          child: SwSearchBar(controller: _q, hint: s('checkout.searchPlaces'), autofocus: true, onChanged: _onChanged, trailing: _loading ? const ALoader(size: ALoaderSize.sm) : null),
        ),
        const SizedBox(height: SwSpace.s2),
        Expanded(
          child: ListView(padding: const EdgeInsets.only(bottom: SwSpace.s10), children: [
            if (!searching) ...[
              _Row(icon: Ic.locateFixed, title: s('checkout.useCurrent'), accent: true, onTap: () async {
                Navigator.of(context).pop(true);
                await ref.read(deliveryPointProvider.notifier).requestAndLocate();
              }),
              _Row(icon: Ic.mapPin, title: s('checkout.setOnMap'), subtitle: s('checkout.moveMap'), onTap: _setOnMap),
              if (saved.isNotEmpty) _Label(s('checkout.savedPlaces')),
              for (final p in saved) _Row(icon: p.str('kind') == 'home' ? Ic.house : p.str('kind') == 'work' ? Ic.briefcase : Ic.bookmark, title: p.str('label', p.str('address')), subtitle: p.str('address'), onTap: () => _pickSaved(p)),
              if (recent.isNotEmpty) _Label(s('checkout.recent')),
              for (final p in recent)
                _Row(
                  icon: Ic.history,
                  title: [p.strN('label'), p.strN('area'), p.strN('address')].firstWhere((x) => x != null && x.isNotEmpty, orElse: () => s('checkout.droppedPin'))!,
                  subtitle: [p.strN('landmarkNote'), p.strN('address')].firstWhere((x) => x != null && x.isNotEmpty, orElse: () => '') ?? '',
                  onTap: () => _pickSaved(p),
                ),
            ] else ...[
              if (_error != null) Padding(padding: const EdgeInsets.all(SwSpace.s5), child: Text(_error!, style: context.type.bodyS.copyWith(color: c.muted))),
              if (_textResults != null) _Label(s('checkout.search.results')),
              if (empty) Padding(padding: const EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s4, SwSpace.s5, SwSpace.s2), child: Text(s('checkout.search.noResults'), style: context.type.bodyS.copyWith(color: c.muted))),
              for (final r in rows) _resultRow(r),
              _Row(icon: Ic.mapPin, title: s('checkout.setOnMap'), subtitle: s('checkout.moveMap'), onTap: _setOnMap),
              // Places results shown outside a Google map must say where they come from (never translated).
              if (_attribution != null && rows.isNotEmpty) GoogleAttribution(text: _attribution!),
            ],
          ]),
        ),
      ]),
    );
  }

  TextSpan _highlight(BuildContext context, String text, List<Json> matches) {
    final base = context.type.titleS;
    if (matches.isEmpty) return TextSpan(text: text, style: base);
    final spans = <TextSpan>[];
    var i = 0;
    for (final m in matches) {
      final a = m.integer('start').clamp(0, text.length), b = m.integer('end').clamp(0, text.length);
      if (a > i) spans.add(TextSpan(text: text.substring(i, a), style: base.copyWith(fontWeight: FontWeight.w500, color: context.sw.muted)));
      spans.add(TextSpan(text: text.substring(a, b), style: base.copyWith(fontWeight: FontWeight.w700)));
      i = b;
    }
    if (i < text.length) spans.add(TextSpan(text: text.substring(i), style: base.copyWith(fontWeight: FontWeight.w500, color: context.sw.muted)));
    return TextSpan(children: spans);
  }
}

class _Label extends StatelessWidget {
  const _Label(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s6, SwSpace.s5, SwSpace.s2),
        child: Text(caps(text), style: context.type.label.copyWith(color: context.sw.muted)),
      );
}

class _Row extends StatelessWidget {
  const _Row({super.key, required this.icon, this.title, this.titleSpan, this.subtitle, required this.onTap, this.onLongPress, this.accent = false, this.dimmed = false});
  final IconData icon;
  final String? title, subtitle;
  final TextSpan? titleSpan;
  final FutureOr<void> Function() onTap;
  final VoidCallback? onLongPress;
  final bool accent, dimmed;
  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    final row = PressableLink(
      onTap: onTap,
      loaderOverlay: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: SwSpace.s5, vertical: SwSpace.s3),
        child: Row(children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(shape: BoxShape.circle, color: accent ? c.accentSoft : c.ink.withValues(alpha: 0.05)),
            child: Icon(icon, size: 18, color: c.ink),
          ),
          const SizedBox(width: SwSpace.s4),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (titleSpan != null) Text.rich(titleSpan!, maxLines: 1, overflow: TextOverflow.ellipsis) else Text(title ?? '', style: context.type.titleS, maxLines: 1, overflow: TextOverflow.ellipsis),
              if (subtitle != null && subtitle!.isNotEmpty) Text(subtitle!, style: context.type.caption.copyWith(color: c.muted), maxLines: 1, overflow: TextOverflow.ellipsis),
            ]),
          ),
        ]),
      ),
    );
    final out = dimmed ? Opacity(opacity: 0.5, child: row) : row;
    return onLongPress == null ? out : GestureDetector(onLongPress: onLongPress, child: out);
  }
}

/// Long-press preview of a Google result: its photo (with the author's credit, as the Places terms require),
/// full address and a "Deliver here" button. The details were prefetched with the search session token.
class _PlacePreview extends ConsumerWidget {
  const _PlacePreview({required this.details, required this.onPick});
  final Future<Json> details;
  final VoidCallback onPick;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final c = context.sw;
    return FutureBuilder<Json>(
      future: details,
      builder: (context, snap) {
        final d = snap.data;
        if (d == null || d.isEmpty) {
          return Padding(padding: const EdgeInsets.fromLTRB(SwSpace.s5 + 56, 0, SwSpace.s5, SwSpace.s3), child: Align(alignment: Alignment.centerLeft, child: Skeleton(width: 200, height: 56)));
        }
        final photo = d.obj('photo');
        final credit = photo?.list('attributions').map((a) => a.str('name')).where((x) => x.isNotEmpty).join(', ');
        return Padding(
          key: const ValueKey('place-preview'),
          padding: const EdgeInsets.fromLTRB(SwSpace.s5 + 56, 0, SwSpace.s5, SwSpace.s3),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (photo != null && photo.strN('url') != null)
              ClipRRect(
                borderRadius: BorderRadius.circular(SwRadius.sm),
                child: SizedBox(width: 88, height: 64, child: Image(image: swImageProvider(photo.str('url')), fit: BoxFit.cover, errorBuilder: (_, _, _) => ColoredBox(color: c.blush))),
              ),
            if (photo != null) const SizedBox(width: SwSpace.s3),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(d.str('address'), style: context.type.bodyS, maxLines: 2, overflow: TextOverflow.ellipsis),
                if (credit != null && credit.isNotEmpty) Text(s('checkout.search.photoBy', {'name': credit}), style: context.type.caption.copyWith(color: c.muted), maxLines: 1, overflow: TextOverflow.ellipsis),
                const SizedBox(height: SwSpace.s2),
                SwButton(label: s('checkout.search.deliverHere'), icon: Ic.check, variant: SwButtonVariant.secondary, onPressed: onPick),
              ]),
            ),
          ]),
        );
      },
    );
  }
}

/// "Google Maps" under Places results shown outside a Google map (Places API policies: never translated, never
/// re-cased).
class GoogleAttribution extends StatelessWidget {
  const GoogleAttribution({super.key, required this.text});
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s4, SwSpace.s5, 0),
        child: Align(
          alignment: Alignment.centerRight,
          child: Text(text, key: const ValueKey('google-attribution'), style: context.type.caption.copyWith(color: context.sw.muted, fontWeight: FontWeight.w600)),
        ),
      );
}

/* ================================================================== set on map */

/// Fixed centre pin over a draggable map ("Move the map to adjust"); the address label updates
/// when the map settles, with an optional one-line landmark note. Optionally save as Home/Work.
class SetOnMapScreen extends ConsumerStatefulWidget {
  /// [accuracy]: opened because the GPS fix was too rough to auto-confirm — shows the accuracy ring around the
  /// fix (until the map is moved) and asks "Is the pin on your door?". [approximate]: the point is approximate
  /// (approximate-only permission, or Wi-Fi positioning) — badged, never trusted as the door.
  const SetOnMapScreen({super.key, this.accuracy, this.approximate = false});
  final double? accuracy;
  final bool approximate;
  @override
  ConsumerState<SetOnMapScreen> createState() => _SetOnMapScreenState();
}

class _SetOnMapScreenState extends ConsumerState<SetOnMapScreen> {
  late final LatLngD _start = ref.read(deliveryPointProvider).point?.point ?? LocationService.testFix.point;
  late LatLngD _at = _start;
  String? _label, _area;
  bool _moving = false, _resolving = false, _moved = false;
  String? _saveAs;
  final _landmark = TextEditingController();
  int _seq = 0;
  SwMapType _mapType = SwMapType.normal;

  /// Street View at the pin (Maps §2): the closest outdoor panorama, looking at the pin — "is this your gate?".
  Json? _sv;

  /// The landmark text we filled in from address descriptors; replaced as the pin moves until the shopper types.
  String? _autoLandmark;

  /// "You're near …" (Maps §3, Nearby Search): up to three named places within 150 m of the pin; a tap writes
  /// "Near X" into the landmark note.
  List<Json> _nearby = const [];

  /// Maps §4 (Roads API): the pin sits inside a block — the nearest road point, offered (never applied silently).
  Json? _road;

  /// Where the camera is sent (a tapped road suggestion); [_jump] re-centres the map on it.
  late LatLngD _camera = _start;
  int _jump = 0;

  @override
  void initState() {
    super.initState();
    final d = ref.read(deliveryPointProvider);
    final own = d.point?.landmark;
    if (own != null && own.isNotEmpty) {
      _landmark.text = own;
    } else if (d.landmarkHint != null) {
      _landmark.text = _autoLandmark = d.landmarkHint!;
    }
    _resolve(_start);
  }

  bool get _streetViewOn => ref.read(configProvider).value?.obj('checkout')?['streetViewPreview'] != false; // on unless switched off

  @override
  void dispose() {
    _landmark.dispose();
    super.dispose();
  }

  Future<void> _resolve(LatLngD p) async {
    final n = ++_seq;
    setState(() { _resolving = true; _moving = false; });
    try {
      final r = await ref.read(apiProvider).get<Json>('/maps/reverse', query: {'lat': p.lat, 'lng': p.lng});
      if (mounted && n == _seq) {
        setState(() {
          _label = r.strN('address');
          _area = r.strN('area');
          final hint = r.strN('landmarkHint');
          if (_landmark.text.isEmpty || _landmark.text == _autoLandmark) {
            _landmark.text = hint ?? '';
            _autoLandmark = hint;
          }
        });
      }
      if (_streetViewOn) unawaited(_streetView(p, n));
      unawaited(_nearbyAt(p, n));
      unawaited(_nearestRoad(p, n));
    } on ApiException {
      if (mounted && n == _seq) setState(() { _label = null; _area = null; });
    } finally {
      if (mounted && n == _seq) setState(() => _resolving = false);
    }
  }

  Future<void> _nearbyAt(LatLngD p, int n) async {
    try {
      final r = await ref.read(apiProvider).get<Json>('/maps/nearby', query: {'lat': p.lat, 'lng': p.lng});
      if (mounted && n == _seq) setState(() => _nearby = r.list('items').take(3).toList());
    } on ApiException {
      if (mounted && n == _seq) setState(() => _nearby = const []);
    }
  }

  Future<void> _nearestRoad(LatLngD p, int n) async {
    try {
      final r = await ref.read(apiProvider).get<Json>('/maps/nearest-road', query: {'lat': p.lat, 'lng': p.lng});
      if (mounted && n == _seq) setState(() => _road = r.flag('suggest') ? r : null);
    } on ApiException {
      if (mounted && n == _seq) setState(() => _road = null);
    }
  }

  void _moveToRoad() {
    final to = LatLngD.fromJson(_road?['location']);
    if (to == null) return;
    HapticFeedback.selectionClick();
    setState(() { _camera = to; _at = to; _jump++; _road = null; _moved = true; });
  }

  void _useNearby(Json place) {
    final note = ref.s('checkout.nearbyNote', {'x': place.str('primary')});
    HapticFeedback.selectionClick();
    setState(() { _landmark.text = note; _autoLandmark = null; });
  }

  Future<void> _streetView(LatLngD p, int n) async {
    try {
      final r = await ref.read(apiProvider).get<Json>('/maps/streetview', query: {'lat': p.lat, 'lng': p.lng});
      if (mounted && n == _seq) setState(() => _sv = r.flag('available') && r.strN('imageUrl') != null ? r : null);
      if (_sv != null) ref.read(deliveryPointProvider.notifier).streetViewShown();
    } on ApiException {
      if (mounted && n == _seq) setState(() => _sv = null);
    }
  }

  Future<void> _confirm() async {
    final p = DeliveryPoint(_at, label: _label, area: _area, landmark: _landmark.text.trim().isEmpty ? null : _landmark.text.trim(), source: PointSource.map);
    ref.read(deliveryPointProvider.notifier).set(p);
    if (_saveAs != null) {
      try {
        await ref.read(apiProvider).post<Json>('/me/places', {'kind': _saveAs, 'lat': _at.lat, 'lng': _at.lng, 'address': _label ?? 'Pinned location', 'area': _area, 'landmarkNote': p.landmark});
        ref.invalidate(placesProvider);
      } on ApiException {
        // Saving is a convenience; the order still uses the pin.
      }
    }
    HapticFeedback.mediumImpact();
    if (mounted) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.s;
    final c = context.sw;
    final sheetH = 300.0 + (_sv != null ? 76 : 0) + (widget.approximate ? 30 : 0) + (_nearby.isNotEmpty ? 44 : 0) + (_road != null ? 44 : 0);
    final provider = ref.watch(configProvider).value?.obj('maps_google')?['provider']?.toString();
    return Scaffold(
      body: Stack(children: [
        Positioned.fill(
          child: Listener(
            onPointerDown: (_) => setState(() => _moving = _moved = true),
            child: SwMap(
              center: _camera,
              fitKey: _jump,
              zoom: 17,
              mapType: _mapType,
              padding: EdgeInsets.only(top: context.safe.top + 56, bottom: sheetH + context.safe.bottom),
              onCameraIdle: (p) {
                _at = p;
                _resolve(p);
              },
            ),
          ),
        ),
        // Where the phone thinks it is: a soft ring of the fix's accuracy, until the shopper moves the map.
        if (widget.accuracy != null)
          Positioned(
            left: 0,
            right: 0,
            top: context.safe.top + 56,
            bottom: sheetH + context.safe.bottom,
            child: IgnorePointer(
              child: Center(
                child: AnimatedOpacity(
                  opacity: _moved ? 0 : 1,
                  duration: SwMotion.base,
                  child: AccuracyRing(radiusPx: accuracyRadiusPx(widget.accuracy!, _start.lat, 17), color: c.mapRider),
                ),
              ),
            ),
          ),
        // Fixed centre pin: lifts while dragging, drops with a soft bounce when the map settles.
        Positioned(
          left: 0,
          right: 0,
          top: context.safe.top + 56,
          bottom: sheetH + context.safe.bottom,
          child: IgnorePointer(
            child: Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                AnimatedSlide(
                  offset: Offset(0, _moving ? -0.35 : 0),
                  duration: const Duration(milliseconds: 220),
                  curve: _moving ? SwMotion.atelier : Curves.elasticOut,
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Container(
                      width: 26,
                      height: 26,
                      decoration: BoxDecoration(shape: BoxShape.circle, color: c.mapClient, border: Border.all(color: c.mapRing, width: 4), boxShadow: [BoxShadow(color: c.ink.withValues(alpha: 0.3), blurRadius: 10, offset: const Offset(0, 4))]),
                    ),
                    Container(width: 2.5, height: 18, color: c.mapClient),
                  ]),
                ),
                AnimatedContainer(duration: const Duration(milliseconds: 220), width: _moving ? 14 : 8, height: 4, decoration: BoxDecoration(color: c.ink.withValues(alpha: _moving ? 0.15 : 0.3), borderRadius: BorderRadius.circular(4))),
                const SizedBox(height: 22),
              ]),
            ),
          ),
        ),
        Positioned(
          top: context.safe.top + SwSpace.s2,
          left: SwSpace.s4,
          child: SwIconButton(icon: Ic.arrowLeft, semanticLabel: s('common.back'), filled: true, onPressed: () => Navigator.of(context).pop(false)),
        ),
        // Satellite with labels: people recognise their roof, gate or the empty plot next door.
        if (satelliteAvailable(provider))
          Positioned(
            top: context.safe.top + SwSpace.s2,
            right: SwSpace.s4,
            child: SwIconButton(
              icon: _mapType == SwMapType.hybrid ? Ic.map : Ic.globe,
              semanticLabel: _mapType == SwMapType.hybrid ? s('checkout.mapView') : s('checkout.satelliteView'),
              filled: true,
              onPressed: () => setState(() => _mapType = _mapType == SwMapType.hybrid ? SwMapType.normal : SwMapType.hybrid),
            ),
          ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: Container(
            padding: EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s5, SwSpace.s5, SwSpace.s5 + context.safe.bottom),
            decoration: BoxDecoration(color: c.surface, borderRadius: const BorderRadius.vertical(top: Radius.circular(SwRadius.lg)), boxShadow: [BoxShadow(color: c.ink.withValues(alpha: 0.12), blurRadius: 40, offset: const Offset(0, -8))]),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (widget.approximate) ...[
                SwChip(s('checkout.approximateBadge'), tone: ChipTone.warning, icon: Ic.info),
                const SizedBox(height: SwSpace.s2),
              ],
              if (widget.accuracy != null) ...[
                Text(s('checkout.confirmPin.title'), style: context.type.titleL),
                const SizedBox(height: 2),
                Text(s('checkout.confirmPin.body', {'meters': widget.accuracy!.round()}), style: context.type.caption.copyWith(color: c.muted)),
                const SizedBox(height: SwSpace.s3),
              ] else ...[
                Text(caps(s('checkout.moveMap')), style: context.type.label.copyWith(color: c.muted)),
                const SizedBox(height: SwSpace.s2),
              ],
              ConstrainedBox(
                // At least two lines tall so the sheet doesn't jump; grows with large text instead of overflowing.
                constraints: const BoxConstraints(minHeight: 52),
                child: AnimatedSwitcher(
                  duration: SwMotion.base,
                  child: _moving || _resolving
                      ? Align(key: const ValueKey('l'), alignment: Alignment.centerLeft, child: Skeleton(width: 220, height: 18))
                      : Column(key: ValueKey(_label), crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(_area ?? _label ?? s('checkout.currentLocation'), style: context.type.titleL, maxLines: 1, overflow: TextOverflow.ellipsis),
                          if (_label != null && _area != null) Text(_label!, style: context.type.caption.copyWith(color: c.muted), maxLines: 1, overflow: TextOverflow.ellipsis),
                        ]),
                ),
              ),
              if (_sv != null) _StreetViewPeek(sv: _sv!),
              if (_nearby.isNotEmpty && !_moving) _NearbyChips(places: _nearby, onTap: _useNearby),
              if (_road != null && !_moving)
                Padding(
                  key: const ValueKey('nearest-road'),
                  padding: const EdgeInsets.only(top: SwSpace.s3),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: ChoiceChipSw(label: s('checkout.nearestRoad', {'meters': _road!.integer('distanceMeters')}), leading: const Icon(Ic.route, size: 14), selected: false, onTap: _moveToRoad),
                  ),
                ),
              const SizedBox(height: SwSpace.s3),
              SwTextField(controller: _landmark, hint: s('checkout.landmarkPlaceholder'), leadingIcon: Ic.flower2, maxLength: 120, textInputAction: TextInputAction.done),
              const SizedBox(height: SwSpace.s3),
              Row(children: [
                Text(s('checkout.saveAs'), style: context.type.caption.copyWith(color: c.muted)),
                const SizedBox(width: SwSpace.s3),
                ChoiceChipSw(label: s('places.home'), leading: const Icon(Ic.house, size: 14), selected: _saveAs == 'home', onTap: () => setState(() => _saveAs = _saveAs == 'home' ? null : 'home')),
                const SizedBox(width: SwSpace.s2),
                ChoiceChipSw(label: s('places.work'), leading: const Icon(Ic.briefcase, size: 14), selected: _saveAs == 'work', onTap: () => setState(() => _saveAs = _saveAs == 'work' ? null : 'work')),
              ]),
              const SizedBox(height: SwSpace.s4),
              SwButton(label: widget.accuracy != null ? s('checkout.confirmPin.cta') : s('checkout.confirmLocation'), icon: Ic.check, large: true, expand: true, haptic: true, onPressed: _moving ? null : _confirm),
            ]),
          ),
        ),
      ]),
    );
  }
}

/// Screen radius of [meters] at [lat] and Web-Mercator [zoom] (logical pixels, 256-px tiles).
double accuracyRadiusPx(double meters, double lat, double zoom) => meters / (156543.03392 * math.cos(lat * math.pi / 180) / math.pow(2, zoom));

/// The "you are somewhere in here" ring: a translucent fill with a thin edge, clamped to stay readable.
class AccuracyRing extends StatelessWidget {
  const AccuracyRing({super.key, required this.radiusPx, required this.color});
  final double radiusPx;
  final Color color;
  @override
  Widget build(BuildContext context) {
    final r = radiusPx.clamp(18.0, 160.0);
    return Container(
      width: r * 2,
      height: r * 2,
      decoration: BoxDecoration(shape: BoxShape.circle, color: color.withValues(alpha: 0.10), border: Border.all(color: color.withValues(alpha: 0.45), width: 1.5)),
    );
  }
}

class _NearbyChips extends ConsumerWidget {
  const _NearbyChips({required this.places, required this.onTap});
  final List<Json> places;
  final void Function(Json) onTap;
  @override
  Widget build(BuildContext context, WidgetRef ref) => Padding(
        key: const ValueKey('nearby-chips'),
        padding: const EdgeInsets.only(top: SwSpace.s3),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [
            Text(ref.s('checkout.nearby'), style: context.type.caption.copyWith(color: context.sw.muted)),
            for (final p in places) ...[
              const SizedBox(width: SwSpace.s2),
              ChoiceChipSw(label: p.str('primary'), leading: const Icon(Ic.flower2, size: 14), selected: false, onTap: () => onTap(p)),
            ],
          ]),
        ),
      );
}

/// A small Street View frame of the pin's street, facing the pin (Google attribution shown with it).
class _StreetViewPeek extends ConsumerWidget {
  const _StreetViewPeek({required this.sv});
  final Json sv;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final c = context.sw;
    final date = sv.strN('date');
    return Padding(
      padding: const EdgeInsets.only(top: SwSpace.s3),
      child: Semantics(
        image: true,
        label: s('checkout.streetView.label'),
        child: Row(children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(SwRadius.sm),
            child: SizedBox(
              width: 104,
              height: 64,
              child: Image(image: swImageProvider(sv.str('imageUrl')), fit: BoxFit.cover, errorBuilder: (_, _, _) => ColoredBox(color: c.blush)),
            ),
          ),
          const SizedBox(width: SwSpace.s3),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(s('checkout.streetView.title'), style: context.type.titleS, maxLines: 1, overflow: TextOverflow.ellipsis),
              Text(
                [s('checkout.streetView.credit'), ?date].join(' · '),
                style: context.type.caption.copyWith(color: c.muted),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}
