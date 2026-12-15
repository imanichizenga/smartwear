import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_map/flutter_map.dart' as fm;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' as gm;
import 'package:latlong2/latlong.dart' as ll;

import '../core/api.dart';
import '../core/follow.dart';
import '../core/traffic.dart';
import '../core/geo.dart';
import '../core/app_providers.dart';
import '../design/theme.dart';
import 'icons.dart';

/// Native Google Maps when the build carries the display key (`--dart-define=MAPS_API_KEY=…`, which
/// the Android build also injects into the manifest; on iOS it also goes in ios/Flutter/Maps.xcconfig).
/// Without a key — or with `--dart-define=MAPS_NATIVE=false`, or under test — the branded plan view
/// renders the same markers and routes, so a keyless build never shows a blank or crashing map.
///
/// Development fallback: while Admin → Settings → Google Maps → Provider is "simulation", debug and staging builds
/// (`--dart-define=STAGING=true`) draw OpenStreetMap tiles through flutter_map (OSM tile usage policy: never in
/// release, attribution shown). Release builds always use the Google Maps SDK. Same markers, routes and camera API.
const _mapsKey = String.fromEnvironment('MAPS_API_KEY');
const _nativeMaps = bool.fromEnvironment('MAPS_NATIVE', defaultValue: _mapsKey != '');
const _staging = bool.fromEnvironment('STAGING');
bool get _underTest => !kIsWeb && Platform.environment['FLUTTER_TEST'] == 'true';
bool get _useNative => _nativeMaps && !_underTest;

/// Whether this build carries the Google Maps key (and native maps aren't switched off). Anything that creates a
/// native Google map view directly (the rider app's Navigation SDK view) must check this first: on Android the
/// Maps SDK throws on a missing key inside the native view, which closes the app with no Dart error to catch.
bool get nativeMapsBuild => _nativeMaps;

/// Debug/staging only — and tests may opt in to render the tile fallback.
@visibleForTesting
bool devTilesForTest = false;

/// Tests swap in a tile provider without the on-disk cache (its file I/O stalls under the fake test clock).
@visibleForTesting
fm.TileProvider? tileProviderForTest;
bool get _devTilesAllowed => (!kReleaseMode || _staging) && (!_underTest || devTilesForTest);

enum MapRenderer { google, osm, plan }

/// Base map look. [hybrid] = satellite imagery with roads and labels (confirm pin, store registration: people
/// recognise their roof or gate). Only the native Google renderer has imagery; the others ignore it.
enum SwMapType { normal, hybrid }

/// The map ID for this platform from the public config (`maps_google.mapIdAndroid` / `mapIdIos`), or null.
String? nativeMapId(Map<String, dynamic>? cfg) {
  if (cfg == null || kIsWeb) return null;
  final v = (Platform.isIOS ? cfg['mapIdIos'] : Platform.isAndroid ? cfg['mapIdAndroid'] : null)?.toString() ?? '';
  return v.isEmpty ? null : v;
}

/// Whether a satellite toggle makes sense for the current maps provider (native Google maps only).
bool satelliteAvailable(String? provider) => mapRendererFor(provider) == MapRenderer.google;

/// Which renderer [SwMap] uses for the current build and maps provider.
MapRenderer mapRendererFor(String? provider) {
  if (_devTilesAllowed && provider == 'simulation') return MapRenderer.osm;
  return _useNative ? MapRenderer.google : MapRenderer.plan;
}

final _reported = <String>{};

/// Reports the first map load per renderer and outcome to `/v1/telemetry/map` (Admin → Settings → Google Maps →
/// Last map load), so after the native key is added the owner can see devices render maps. Never throws.
void reportMapLoad(WidgetRef ref, MapRenderer r, {String? error}) {
  if (_underTest) return;
  final status = error == null ? 'ready' : 'failed';
  if (!_reported.add('$status:${r.name}')) return;
  final platform = kIsWeb ? 'web' : (Platform.isIOS ? 'ios' : 'android');
  ref.read(apiProvider).post<Json>('/telemetry/map', {'platform': platform, 'status': status, 'renderer': r.name, if (error != null) 'error': error.length > 300 ? error.substring(0, 300) : error, 'appVersion': appVersion}).ignore();
}

enum PinKind { client, rider, store }

class SwMarker {
  const SwMarker(this.id, this.kind, this.point, {this.heading, this.label, this.speed, this.track, this.merged = false, this.chip = false});
  final String id;
  final PinKind kind;
  final LatLngD point;
  final double? heading;
  final String? label;

  /// m/s from the fix (dead reckoning between late fixes).
  final double? speed;

  /// Rider markers: the route they are on — the dot moves along it between fixes, never across buildings.
  final List<LatLngD>? track;

  /// Store / client markers: the rider is right here (within ~30 m), drawn as a blue ring around this marker
  /// instead of a second dot on top of it.
  final bool merged;

  /// Show [label] as a name chip under the marker (the store on the rider's order map).
  final bool chip;
}

class SwRoute {
  const SwRoute(this.id, this.points, {this.dashed = false, this.color, this.faded = false, this.traffic, this.overlay = false});
  final String id;
  final List<LatLngD> points;
  final bool dashed;

  /// Maps §4: Google's speed reading intervals for [points] (`[{from, to, speed}]`). Slow stretches are drawn amber
  /// and jams deep red on top of the route, once its draw-on has finished (core/traffic.dart).
  final List<dynamic>? traffic;

  /// A traffic stretch laid over a route: no casing, no draw-on (internal; see [withTraffic]).
  final bool overlay;

  /// Overrides the default colour (dashed = gold, solid = route ink).
  final Color? color;

  /// The part already travelled: drawn soft, without the white casing.
  final bool faded;

  /// Identity of the line's shape: a new route (or new endpoints) re-plays the draw-on.
  String get signature => points.isEmpty ? id : '$id:${points.length}:${points.first.lat.toStringAsFixed(4)},${points.first.lng.toStringAsFixed(4)}:${points.last.lat.toStringAsFixed(4)},${points.last.lng.toStringAsFixed(4)}';
}

/// [routes] plus their slow / jammed stretches as overlay routes, drawn after (above) everything else.
List<SwRoute> withTraffic(List<SwRoute> routes, SwColors c) {
  final overlays = <SwRoute>[
    for (final r in routes)
      if (!r.dashed && !r.faded && (r.traffic?.isNotEmpty ?? false))
        for (final (k, s) in trafficSegments(r.points, r.traffic).indexed)
          SwRoute('${r.id}-traffic-$k', s.points, color: s.speed == TrafficSpeed.jam ? c.mapTrafficJam : c.mapTrafficSlow, overlay: true),
  ];
  return overlays.isEmpty ? routes : [...routes, ...overlays];
}

/// The first [t] (0–1) of a polyline by length — used to "sew" a route onto the map.
List<LatLngD> partialRoute(List<LatLngD> pts, double t) {
  if (t >= 1 || pts.length < 2) return pts;
  if (t <= 0) return [pts.first];
  final seg = [for (var i = 1; i < pts.length; i++) distanceMeters(pts[i - 1], pts[i])];
  final total = seg.fold<double>(0, (a, b) => a + b);
  var left = total * t;
  final out = [pts.first];
  for (var i = 0; i < seg.length; i++) {
    if (left >= seg[i]) {
      out.add(pts[i + 1]);
      left -= seg[i];
    } else {
      out.add(pts[i].lerp(pts[i + 1], seg[i] == 0 ? 0 : left / seg[i]));
      break;
    }
  }
  return out;
}

/// Route motion shared by both renderers: a 900 ms draw-on whenever a route appears or changes,
/// then (plan view) a slow gold "stitch" travelling from rider to client — the A loader's
/// crossbar, echoed on the map. Reduce Motion shows the finished line.
mixin _RouteDrawing<T extends StatefulWidget> on State<T>, TickerProvider {
  late final AnimationController draw = AnimationController(vsync: this, duration: const Duration(milliseconds: 900))..addListener(onDraw);
  late final AnimationController stitch = AnimationController(vsync: this, duration: const Duration(milliseconds: 2600));
  String _sig = '';

  void onDraw();

  void syncRoutes(List<SwRoute> routes, {required bool reduce, bool loopStitch = true}) {
    final sig = routes.map((r) => r.signature).join('|');
    if (sig == _sig) return;
    _sig = sig;
    if (reduce || routes.isEmpty) {
      draw.value = 1;
      stitch.stop();
      return;
    }
    draw.forward(from: 0);
    if (loopStitch && routes.any((r) => !r.dashed && r.points.length > 1)) {
      if (!stitch.isAnimating) stitch.repeat();
    } else {
      stitch.stop();
    }
  }

  double get drawT => Curves.easeInOutCubic.transform(draw.value);

  void disposeRoutes() {
    draw.dispose();
    stitch.dispose();
  }
}

/// The one map of the app (checkout, set-on-map, tracking, Rider Mode).
/// * client = black dot with white ring + soft pulsing halo
/// * rider = blue dot with white ring + heading arrow, gliding between fixes
/// * store/office = blue dot with a store glyph
class SwMap extends ConsumerStatefulWidget {
  const SwMap({
    super.key,
    this.markers = const [],
    this.routes = const [],
    this.padding = EdgeInsets.zero,
    this.fitKey,
    this.center,
    this.zoom = 14.5,
    this.maxZoom = 17,
    this.interactive = true,
    this.onCameraIdle,
    this.searching = false,
    this.mapType = SwMapType.normal,
    this.traffic = false,
  });

  final SwMapType mapType;

  /// Maps §6: Google's live traffic layer (native Google maps only; the toggle is hidden elsewhere).
  final bool traffic;

  final List<SwMarker> markers;
  final List<SwRoute> routes;

  /// Space covered by sheets/headers, so fitted content stays visible. Fits frame everything inside the rest of
  /// the map with a small margin; pass the current sheet height (per snap) so the frame is never too small.
  final EdgeInsets padding;

  /// Changing it re-fits the camera to all markers and routes (animated; instant with Reduce Motion).
  final Object? fitKey;

  /// Fixed camera centre (set-on-map); with [onCameraIdle] the map reports where it settled.
  final LatLngD? center;
  final double zoom;

  /// The closest a fit may zoom in, so points a few metres apart still keep some street around them.
  final double maxZoom;
  final bool interactive;
  final ValueChanged<LatLngD>? onCameraIdle;

  /// Expanding radius rings around the client dot ("Finding your rider…").
  final bool searching;

  @override
  ConsumerState<SwMap> createState() => _SwMapState();
}

class _SwMapState extends ConsumerState<SwMap> {
  @override
  Widget build(BuildContext context) {
    final provider = ref.watch(configProvider).value?.obj('maps_google')?['provider']?.toString();
    final renderer = mapRendererFor(provider);
    if (renderer == MapRenderer.plan) WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? reportMapLoad(ref, MapRenderer.plan) : null);
    final map = switch (renderer) {
      MapRenderer.google => _NativeMap(widget: widget),
      MapRenderer.osm => _TileMap(widget: widget),
      MapRenderer.plan => _PlanMap(widget: widget),
    };
    return Stack(fit: StackFit.expand, children: [
      map,
      if (widget.searching) IgnorePointer(child: _SearchRings(padding: widget.padding)),
    ]);
  }
}

/* ================================================================== fitting */

/// Margin kept around fitted content inside the padded area (marker radius + a little air).
const _fitMargin = 28.0;

/// Bounds of [pts], widened to at least the span shown at [maxZoom] (≈ 256 dp tiles), so two close points
/// don't fill the screen edge to edge. Returns (south, west, north, east).
(double, double, double, double) fitBounds(List<LatLngD> pts, {required double maxZoom, Size? viewport}) {
  var s = pts.first.lat, n = s, w = pts.first.lng, e = w;
  for (final p in pts) {
    s = math.min(s, p.lat);
    n = math.max(n, p.lat);
    w = math.min(w, p.lng);
    e = math.max(e, p.lng);
  }
  final vw = viewport?.width ?? 360;
  final minLng = vw / (256 * math.pow(2, maxZoom)) * 360;
  if (e - w < minLng) {
    final c = (e + w) / 2;
    w = c - minLng / 2;
    e = c + minLng / 2;
  }
  final minLat = minLng * math.cos(((s + n) / 2) * math.pi / 180) * ((viewport?.height ?? 360) / vw).clamp(0.4, 2.5);
  if (n - s < minLat) {
    final c = (n + s) / 2;
    s = c - minLat / 2;
    n = c + minLat / 2;
  }
  return (s, w, n, e);
}

/* ================================================================== gliding positions */

/// Moves each rider marker smoothly between realtime fixes with [RouteFollower] (core/follow.dart): along its
/// `track` over the gap between fixes, never backwards, dead-reckoning ≤ 3 s, bearing eased. Reduce Motion snaps.
class _Glide {
  _Glide(this.follower);
  final RouteFollower follower;
  LatLngD? fix;
  double? fixHeading;
  String trackKey = '';
  FollowState? shown;
}

String _trackKey(List<LatLngD>? t) => t == null || t.length < 2 ? '' : '${t.length}:${t.first.lat},${t.first.lng}:${t.last.lat}';

mixin _Gliding<T extends StatefulWidget> on State<T>, TickerProvider {
  final Map<String, _Glide> glides = {};
  Ticker? _ticker;
  final Stopwatch _clock = Stopwatch()..start();

  double get _now => _clock.elapsedMicroseconds / 1000;

  void syncGlides(List<SwMarker> markers) {
    // Reduce Motion from the platform (no BuildContext dependency: this also runs from initState).
    final reduce = WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.disableAnimations;
    final ids = <String>{};
    final now = _now;
    for (final m in markers.where((m) => m.kind == PinKind.rider)) {
      ids.add(m.id);
      final g = glides.putIfAbsent(m.id, () => _Glide(RouteFollower(reduceMotion: reduce)));
      final tk = _trackKey(m.track);
      if (tk != g.trackKey) {
        g.trackKey = tk;
        g.follower.setRoute(m.track, now);
      }
      if (g.fix != m.point || g.fixHeading != m.heading) {
        g.fix = m.point;
        g.fixHeading = m.heading;
        g.follower.push(m.point, now, heading: m.heading, speed: m.speed);
        g.shown = g.follower.state(now);
      }
    }
    glides.removeWhere((k, _) => !ids.contains(k));
    _ticker ??= createTicker(_tick);
    if (!_ticker!.isActive) _ticker!.start();
  }

  void _tick(Duration _) {
    final now = _now;
    var moving = false;
    for (final g in glides.values) {
      g.shown = g.follower.state(now);
      moving = g.follower.moving(now) || moving;
    }
    onGlide();
    if (!moving) _ticker?.stop();
  }

  void onGlide();

  LatLngD shown(SwMarker m) => m.kind == PinKind.rider ? (glides[m.id]?.shown?.point ?? m.point) : m.point;
  double? shownHeading(SwMarker m) => m.kind == PinKind.rider ? (glides[m.id]?.shown?.heading ?? m.heading) : null;

  void disposeGlides() => _ticker?.dispose();
}

/* ================================================================== native Google map */

class _NativeMap extends ConsumerStatefulWidget {
  const _NativeMap({required this.widget});
  final SwMap widget;
  @override
  ConsumerState<_NativeMap> createState() => _NativeMapState();
}

class _NativeMapState extends ConsumerState<_NativeMap> with TickerProviderStateMixin, _Gliding, _RouteDrawing {
  gm.GoogleMapController? _c;
  Object? _fitted;
  final Map<String, gm.BitmapDescriptor> _icons = {};
  LatLngD? _camera;

  SwMap get w => widget.widget;

  @override
  void initState() {
    super.initState();
    syncGlides(w.markers);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Native polylines are re-sent per frame only during the short draw-on (no looping stitch).
    syncRoutes(w.routes, reduce: context.reduceMotion, loopStitch: false);
  }

  @override
  void didUpdateWidget(covariant _NativeMap old) {
    super.didUpdateWidget(old);
    syncGlides(w.markers);
    syncRoutes(w.routes, reduce: context.reduceMotion, loopStitch: false);
    if (w.fitKey != _fitted) _fit();
  }

  @override
  void onDraw() => setState(() {});

  @override
  void dispose() {
    disposeGlides();
    disposeRoutes();
    super.dispose();
  }

  @override
  void onGlide() => setState(() {});

  Future<void> _ensureIcons(BuildContext context) async {
    if (_icons.isNotEmpty) return;
    final c = context.sw;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final entries = await Future.wait([
      _paintPin(PinKind.client, c, dpr).then((b) => MapEntry('client', b)),
      _paintPin(PinKind.rider, c, dpr).then((b) => MapEntry('rider', b)),
      _paintPin(PinKind.store, c, dpr).then((b) => MapEntry('store', b)),
      _paintPin(PinKind.client, c, dpr, merged: true).then((b) => MapEntry('client-merged', b)),
      _paintPin(PinKind.store, c, dpr, merged: true).then((b) => MapEntry('store-merged', b)),
    ]);
    if (!mounted) return;
    setState(() => _icons.addEntries(entries.map((e) => MapEntry(e.key, gm.BitmapDescriptor.bytes(e.value, imagePixelRatio: dpr)))));
  }

  void _fit() {
    final c = _c;
    if (c == null) return;
    _fitted = w.fitKey;
    if (w.center != null) {
      c.moveCamera(gm.CameraUpdate.newLatLngZoom(_ll(w.center!), w.zoom));
      return;
    }
    final pts = [...w.markers.map((m) => m.point), ...w.routes.expand((r) => r.points)];
    if (pts.isEmpty) return;
    if (pts.length == 1) {
      c.animateCamera(gm.CameraUpdate.newLatLngZoom(_ll(pts.first), w.zoom));
      return;
    }
    final (s, west, n, e) = fitBounds(pts, maxZoom: w.maxZoom, viewport: context.size);
    final update = gm.CameraUpdate.newLatLngBounds(gm.LatLngBounds(southwest: gm.LatLng(s, west), northeast: gm.LatLng(n, e)), _fitMargin);
    // After this frame: the map must have its new padding (a sheet snap changes it) before it fits inside it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _c != c) return;
      context.reduceMotion ? c.moveCamera(update) : c.animateCamera(update);
    });
  }

  @override
  Widget build(BuildContext context) {
    unawaited(_ensureIcons(context));
    final c = context.sw;
    final cfg = ref.watch(configProvider).value?.obj('maps_google');
    final style = cfg == null ? null : (context.isDark ? cfg['mapStyleDark'] : cfg['mapStyleLight']);
    final start = w.center ?? (w.markers.isNotEmpty ? w.markers.first.point : darEsSalaam);
    // Maps §6: cloud-based styling. A map ID (one per platform, set in Admin → Settings → Google Maps) carries the
    // brand's light and dark styles; the scheme is fixed when the map is created, so the map is rebuilt on a theme
    // change. Without one, the JSON styles keep the same look.
    final mapId = nativeMapId(cfg);
    return gm.GoogleMap(
      key: mapId == null ? null : ValueKey('gm-${context.isDark ? 'dark' : 'light'}'),
      mapId: mapId,
      colorScheme: mapId == null ? null : (context.isDark ? gm.MapColorScheme.dark : gm.MapColorScheme.light),
      trafficEnabled: w.traffic,
      initialCameraPosition: gm.CameraPosition(target: _ll(start), zoom: w.zoom),
      // Styles only apply to the vector base map; satellite imagery keeps Google's labels.
      style: mapId == null && w.mapType == SwMapType.normal && style is List && style.isNotEmpty ? jsonEncode(style) : null,
      mapType: w.mapType == SwMapType.hybrid ? gm.MapType.hybrid : gm.MapType.normal,
      padding: w.padding,
      myLocationEnabled: false,
      myLocationButtonEnabled: false,
      zoomControlsEnabled: false,
      mapToolbarEnabled: false,
      compassEnabled: false,
      buildingsEnabled: false,
      rotateGesturesEnabled: w.interactive,
      scrollGesturesEnabled: w.interactive,
      zoomGesturesEnabled: w.interactive,
      tiltGesturesEnabled: false,
      onMapCreated: (ctl) {
        _c = ctl;
        _fit();
        reportMapLoad(ref, MapRenderer.google);
      },
      onCameraMove: (p) => _camera = LatLngD(p.target.latitude, p.target.longitude),
      onCameraIdle: () {
        if (_camera != null) w.onCameraIdle?.call(_camera!);
      },
      markers: {
        if (_icons.isNotEmpty)
          for (final m in w.markers)
            gm.Marker(
              markerId: gm.MarkerId(m.id),
              position: _ll(shown(m)),
              icon: _icons[m.merged ? '${m.kind.name}-merged' : m.kind.name] ?? _icons[m.kind.name]!,
              anchor: const Offset(0.5, 0.5),
              flat: m.kind == PinKind.rider,
              rotation: shownHeading(m) ?? 0,
              zIndexInt: m.kind == PinKind.rider ? 3 : m.kind == PinKind.client ? 2 : 1,
              infoWindow: m.label == null ? gm.InfoWindow.noText : gm.InfoWindow(title: m.label),
            ),
      },
      polylines: {
        for (final r in withTraffic(w.routes, c))
          if (!r.overlay || drawT >= 1)
          gm.Polyline(
            polylineId: gm.PolylineId(r.id),
            points: partialRoute(r.points, drawT).map(_ll).toList(),
            color: _routeColor(r, c, context.isDark),
            width: r.dashed || r.faded ? 3 : 5,
            zIndex: r.faded ? 0 : r.overlay ? 2 : 1,
            patterns: r.dashed ? [gm.PatternItem.dot, gm.PatternItem.gap(12)] : const [],
            jointType: gm.JointType.round,
            startCap: gm.Cap.roundCap,
            endCap: gm.Cap.roundCap,
          ),
      },
    );
  }

  static gm.LatLng _ll(LatLngD p) => gm.LatLng(p.lat, p.lng);
}

/// Paints a marker bitmap with exactly the plan-view visuals (no external assets).
Color _routeColor(SwRoute r, SwColors c, bool dark) {
  final base = r.color ?? (r.dashed ? c.mapRouteSecondary : (dark ? c.ink : c.mapRoute));
  return r.faded ? base.withValues(alpha: 0.3) : base;
}

Future<Uint8List> _paintPin(PinKind kind, SwColors c, double dpr, {bool merged = false}) async {
  final logical = (kind == PinKind.store ? 34.0 : kind == PinKind.rider ? 40.0 : 26.0) + (merged ? 18 : 0);
  final size = logical * dpr;
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec)..scale(dpr);
  final o = Offset(logical / 2, logical / 2);
  final shadow = Paint()
    ..color = const Color(0x40000000)
    ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3);
  if (merged) {
    final r = kind == PinKind.store ? 21.0 : 16.0;
    canvas.drawCircle(o, r + 2, Paint()..color = c.mapRider.withValues(alpha: 0.18));
    canvas.drawCircle(o, r, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..color = c.mapRider);
  }
  switch (kind) {
    case PinKind.client:
      canvas.drawCircle(o.translate(0, 1), 9, shadow);
      canvas.drawCircle(o, 9, Paint()..color = c.mapRing);
      canvas.drawCircle(o, 6, Paint()..color = c.mapClient);
    case PinKind.rider:
      // Heading arrow points north; the marker is rotated to the rider's bearing.
      final arrow = Path()
        ..moveTo(o.dx, o.dy - 19)
        ..lineTo(o.dx + 6, o.dy - 10)
        ..lineTo(o.dx, o.dy - 12.5)
        ..lineTo(o.dx - 6, o.dy - 10)
        ..close();
      canvas.drawPath(arrow, Paint()..color = c.mapRider);
      canvas.drawCircle(o.translate(0, 1), 10, shadow);
      canvas.drawCircle(o, 10, Paint()..color = c.mapRing);
      canvas.drawCircle(o, 7, Paint()..color = c.mapRider);
    case PinKind.store:
      canvas.drawCircle(o.translate(0, 1), 14, shadow);
      canvas.drawCircle(o, 14, Paint()..color = c.mapRing);
      canvas.drawCircle(o, 11, Paint()..color = c.mapOffice);
      final tp = TextPainter(text: TextSpan(text: String.fromCharCode(Ic.store.codePoint), style: TextStyle(fontFamily: Ic.store.fontFamily, fontSize: 13, color: c.mapRing)), textDirection: TextDirection.ltr)..layout();
      tp.paint(canvas, o - Offset(tp.width / 2, tp.height / 2));
  }
  final img = await rec.endRecording().toImage(size.ceil(), size.ceil());
  final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
  return bytes!.buffer.asUint8List();
}

/* ================================================================== OpenStreetMap tiles (dev fallback) */

class _TileMap extends ConsumerStatefulWidget {
  const _TileMap({required this.widget});
  final SwMap widget;
  @override
  ConsumerState<_TileMap> createState() => _TileMapState();
}

class _TileMapState extends ConsumerState<_TileMap> with TickerProviderStateMixin, _Gliding, _RouteDrawing {
  final _ctl = fm.MapController();
  bool _ready = false;
  Object? _fitted;

  SwMap get w => widget.widget;

  @override
  void initState() {
    super.initState();
    syncGlides(w.markers);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    syncRoutes(w.routes, reduce: context.reduceMotion, loopStitch: false);
  }

  @override
  void didUpdateWidget(covariant _TileMap old) {
    super.didUpdateWidget(old);
    syncGlides(w.markers);
    syncRoutes(w.routes, reduce: context.reduceMotion, loopStitch: false);
    if (_ready && w.fitKey != _fitted) _fit();
  }

  @override
  void onDraw() => setState(() {});

  @override
  void onGlide() => setState(() {});

  @override
  void dispose() {
    disposeGlides();
    disposeRoutes();
    _ctl.dispose();
    super.dispose();
  }

  static ll.LatLng _ll(LatLngD p) => ll.LatLng(p.lat, p.lng);

  void _fit() {
    _fitted = w.fitKey;
    if (w.center != null) {
      _ctl.move(_ll(w.center!), w.zoom);
      return;
    }
    final pts = [...w.markers.map((m) => m.point), ...w.routes.expand((r) => r.points)];
    if (pts.isEmpty) return;
    if (pts.length == 1) {
      _ctl.move(_ll(pts.first), w.zoom);
      return;
    }
    _ctl.fitCamera(fm.CameraFit.coordinates(coordinates: pts.map(_ll).toList(), padding: w.padding + const EdgeInsets.all(_fitMargin + 8), maxZoom: w.maxZoom));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    final dark = context.isDark;
    final start = w.center ?? (w.markers.isNotEmpty ? w.markers.first.point : darEsSalaam);
    // Greyscale toward the brand's minimal silver (light) / charcoal (dark) Google styles.
    final tone = dark
        ? const ColorFilter.matrix([-0.25, -0.5, -0.08, 0, 205, -0.25, -0.5, -0.08, 0, 205, -0.25, -0.5, -0.08, 0, 210, 0, 0, 0, 1, 0])
        : const ColorFilter.matrix([0.2, 0.62, 0.09, 0, 14, 0.2, 0.62, 0.09, 0, 13, 0.2, 0.62, 0.09, 0, 10, 0, 0, 0, 1, 0]);
    return fm.FlutterMap(
      mapController: _ctl,
      options: fm.MapOptions(
        initialCenter: _ll(start),
        initialZoom: w.zoom,
        backgroundColor: c.canvas,
        interactionOptions: fm.InteractionOptions(flags: w.interactive ? fm.InteractiveFlag.all & ~fm.InteractiveFlag.rotate : fm.InteractiveFlag.none),
        onMapReady: () {
          _ready = true;
          _fit();
        },
        onMapEvent: (e) {
          if (e is fm.MapEventMoveEnd || e is fm.MapEventFlingAnimationEnd || e is fm.MapEventDoubleTapZoomEnd || e is fm.MapEventScrollWheelZoom) {
            final cc = _ctl.camera.center;
            w.onCameraIdle?.call(LatLngD(cc.latitude, cc.longitude));
          }
        },
      ),
      children: [
        ColorFiltered(
          colorFilter: tone,
          child: fm.TileLayer(
            urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
            userAgentPackageName: 'africa.smartwear.app',
            tileProvider: tileProviderForTest,
            maxZoom: 19,
            tileBuilder: (context, tile, image) {
              reportMapLoad(ref, MapRenderer.osm);
              return tile;
            },
            errorTileCallback: (tile, error, stack) => reportMapLoad(ref, MapRenderer.osm, error: 'OpenStreetMap tile failed: $error'),
          ),
        ),
        fm.PolylineLayer(polylines: [
          for (final r in withTraffic(w.routes, c))
            if (r.points.length > 1 && (!r.overlay || drawT >= 1))
              fm.Polyline(
                points: partialRoute(r.points, drawT).map(_ll).toList(),
                strokeWidth: r.dashed || r.faded ? 3 : 5,
                color: _routeColor(r, c, dark),
                borderStrokeWidth: r.dashed || r.faded || r.overlay ? 0 : 2,
                borderColor: c.surface,
                pattern: r.dashed ? const fm.StrokePattern.dotted(spacingFactor: 3) : const fm.StrokePattern.solid(),
              ),
        ]),
        fm.MarkerLayer(markers: [
          for (final m in w.markers)
            fm.Marker(
              key: ValueKey('pin-${m.id}'),
              point: _ll(shown(m)),
              width: m.chip ? 180 : 60,
              height: m.chip ? 124 : 60,
              child: IgnorePointer(child: _PinWithChip(m: m, heading: shownHeading(m))),
            ),
        ]),
        // OSM policy: attribution always visible — kept above any sheet covering the map.
        Padding(
          padding: w.padding,
          child: fm.SimpleAttributionLayer(alignment: Alignment.bottomLeft, backgroundColor: c.surface.withValues(alpha: 0.8), builder: (_) => const Text('© OpenStreetMap contributors', style: TextStyle(fontSize: 10))),
        ),
      ],
    );
  }
}

/* ================================================================== plan view (no native maps) */

class _PlanMap extends StatefulWidget {
  const _PlanMap({required this.widget});
  final SwMap widget;
  @override
  State<_PlanMap> createState() => _PlanMapState();
}

class _PlanMapState extends State<_PlanMap> with TickerProviderStateMixin, _Gliding, _RouteDrawing {
  Offset _pan = Offset.zero;
  double _k = 1, _k0 = 1;
  Offset _pan0 = Offset.zero, _focal0 = Offset.zero;
  Object? _fitted;

  // The camera glides from the last frame to a new fit (sheet snap, re-route, new markers) instead of jumping.
  // (forward() notifies synchronously from inside build — that frame is already being built, so no setState then.)
  late final AnimationController _cam = AnimationController(vsync: this, duration: SwMotion.slow)
    ..addListener(() {
      if (SchedulerBinding.instance.schedulerPhase != SchedulerPhase.persistentCallbacks) setState(() {});
    });
  _Projection? _from, _to;

  SwMap get w => widget.widget;

  @override
  void initState() {
    super.initState();
    syncGlides(w.markers);
    _fitted = w.fitKey;
  }

  _Projection _camera(_Projection target, bool reduce) {
    final to = _to;
    if (to == null || reduce) {
      _to = target;
      _from = null;
      return target;
    }
    if (!to.closeTo(target)) {
      _from = _shownProj(to);
      _to = target;
      _cam.forward(from: 0);
    }
    return _shownProj(_to!);
  }

  _Projection _shownProj(_Projection to) {
    final from = _from;
    if (from == null || !_cam.isAnimating) return to;
    return _Projection.lerp(from, to, SwMotion.atelier.transform(_cam.value));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    syncRoutes(w.routes, reduce: context.reduceMotion);
  }

  @override
  void onDraw() => setState(() {});

  @override
  void didUpdateWidget(covariant _PlanMap old) {
    super.didUpdateWidget(old);
    syncGlides(w.markers);
    syncRoutes(w.routes, reduce: context.reduceMotion);
    if (w.fitKey != _fitted) {
      _fitted = w.fitKey;
      _pan = Offset.zero;
      _k = 1;
    }
  }

  @override
  void dispose() {
    _cam.dispose();
    disposeGlides();
    disposeRoutes();
    super.dispose();
  }

  @override
  void onGlide() => setState(() {});

  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    final reduce = context.reduceMotion;
    return LayoutBuilder(builder: (context, box) {
      final size = Size(box.maxWidth, box.maxHeight);
      final inner = w.padding.deflateRect(Offset.zero & size);
      final proj = _camera(
        _Projection.fit(
          w.center != null ? [w.center!] : [...w.markers.map((m) => m.point), ...w.routes.expand((r) => r.points)],
          inner.deflate(_fitMargin),
          zoomForSingle: w.zoom,
          maxZoom: w.maxZoom,
        ),
        reduce,
      );
      Offset at(LatLngD p) => (proj.toScreen(p) - inner.center) * _k + inner.center + _pan;
      final body = Stack(clipBehavior: Clip.hardEdge, children: [
        Positioned.fill(
          child: AnimatedBuilder(
            animation: stitch,
            builder: (_, _) => CustomPaint(painter: _PlanPainter(c: c, routes: withTraffic(w.routes, c), at: at, grid: 28 * _k, origin: inner.center + _pan, dark: context.isDark, draw: drawT, stitch: stitch.isAnimating ? stitch.value : null)),
          ),
        ),
        for (final m in w.markers)
          Positioned(
            left: at(shown(m)).dx - (m.chip ? 90 : 30),
            top: at(shown(m)).dy - (m.chip ? 62 : 30),
            width: m.chip ? 180 : 60,
            height: m.chip ? 124 : 60,
            child: IgnorePointer(child: _PinWithChip(m: m, heading: shownHeading(m))),
          ),
      ]);
      if (!w.interactive) return body;
      return GestureDetector(
        onScaleStart: (d) {
          _k0 = _k;
          _pan0 = _pan;
          _focal0 = d.localFocalPoint;
        },
        onScaleUpdate: (d) => setState(() {
          _k = (_k0 * d.scale).clamp(0.5, 8);
          _pan = _pan0 + (d.localFocalPoint - _focal0);
        }),
        onScaleEnd: (_) {
          if (w.onCameraIdle != null) {
            final centre = (inner.center - _pan - inner.center) / _k + inner.center;
            w.onCameraIdle!(proj.toLatLng(centre));
          }
        },
        child: body,
      );
    });
  }
}

class _Projection {
  _Projection(this.cx, this.cy, this.scale, this.screenCenter);
  final double cx, cy, scale;
  final Offset screenCenter;

  static double _merc(double lat) => math.log(math.tan(math.pi / 4 + lat * math.pi / 360)) * 180 / math.pi;
  static double _unmerc(double y) => (2 * math.atan(math.exp(y * math.pi / 180)) - math.pi / 2) * 180 / math.pi;

  /// Pixels per degree at a zoom level (256 dp tiles, like Google and OSM).
  static double _scaleAt(double zoom) => 256 * math.pow(2, zoom) / 360;

  static _Projection lerp(_Projection a, _Projection b, double t) => _Projection(
        a.cx + (b.cx - a.cx) * t,
        a.cy + (b.cy - a.cy) * t,
        // Zoom eases in log space, like a real map camera.
        math.exp(math.log(a.scale) + (math.log(b.scale) - math.log(a.scale)) * t),
        Offset.lerp(a.screenCenter, b.screenCenter, t)!,
      );

  /// Same frame within half a pixel.
  bool closeTo(_Projection o) =>
      ((cx - o.cx) * scale).abs() < 0.5 && ((cy - o.cy) * scale).abs() < 0.5 && (scale / o.scale - 1).abs() < 0.002 && (screenCenter - o.screenCenter).distance < 0.5;

  factory _Projection.fit(List<LatLngD> pts, Rect r, {double zoomForSingle = 15, double maxZoom = 17}) {
    if (pts.isEmpty) pts = const [darEsSalaam];
    var s = pts.first.lat, n = s, w = pts.first.lng, e = w;
    for (final p in pts) {
      s = math.min(s, p.lat);
      n = math.max(n, p.lat);
      w = math.min(w, p.lng);
      e = math.max(e, p.lng);
    }
    final dx = e - w, dy = _merc(n) - _merc(s);
    // A single point gets a neighbourhood frame at [zoomForSingle]; several points fill the frame, but never
    // closer than [maxZoom] (two dots metres apart still show the street around them).
    final scale = (dx < 1e-9 && dy < 1e-9)
        ? _scaleAt(zoomForSingle)
        : math.min(math.min(dx < 1e-9 ? double.infinity : r.width / dx, dy < 1e-9 ? double.infinity : r.height / dy), _scaleAt(maxZoom));
    return _Projection((w + e) / 2, (_merc(s) + _merc(n)) / 2, scale, r.center);
  }

  Offset toScreen(LatLngD p) => screenCenter + Offset((p.lng - cx) * scale, -(_merc(p.lat) - cy) * scale);
  LatLngD toLatLng(Offset o) => LatLngD(_unmerc(cy - (o.dy - screenCenter.dy) / scale), cx + (o.dx - screenCenter.dx) / scale);
}

class _PlanPainter extends CustomPainter {
  _PlanPainter({required this.c, required this.routes, required this.at, required this.grid, required this.origin, required this.dark, this.draw = 1, this.stitch});
  final double draw;
  final double? stitch;
  final SwColors c;
  final List<SwRoute> routes;
  final Offset Function(LatLngD) at;
  final double grid;
  final Offset origin;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = c.canvas);
    // Soft "blocks" give the plan a city feel without pretending to be a street map.
    final block = Paint()..color = c.ink.withValues(alpha: dark ? 0.035 : 0.025);
    final g = grid * 4;
    final ox = origin.dx % g, oy = origin.dy % g;
    for (var x = ox - g; x < size.width + g; x += g) {
      for (var y = oy - g; y < size.height + g; y += g) {
        canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x + 6, y + 6, g - 12, g - 12), const Radius.circular(6)), block);
      }
    }
    final dot = Paint()..color = c.ink.withValues(alpha: 0.08);
    for (var x = origin.dx % grid; x < size.width; x += grid) {
      for (var y = origin.dy % grid; y < size.height; y += grid) {
        canvas.drawCircle(Offset(x, y), 0.9, dot);
      }
    }
    for (final r in routes) {
      if (r.points.length < 2 || (r.overlay && draw < 1)) continue;
      final pts = partialRoute(r.points, draw);
      final path = Path()..moveTo(at(pts.first).dx, at(pts.first).dy);
      for (final p in pts.skip(1)) {
        final o = at(p);
        path.lineTo(o.dx, o.dy);
      }
      if (r.overlay) {
        canvas.drawPath(path, Paint()
          ..color = _routeColor(r, c, dark)
          ..strokeWidth = 4.5
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round);
      } else if (r.faded) {
        canvas.drawPath(path, Paint()
          ..color = _routeColor(r, c, dark)
          ..strokeWidth = 3.5
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round);
      } else if (r.dashed) {
        final paint = Paint()
          ..color = _routeColor(r, c, dark)
          ..strokeWidth = 3
          ..strokeCap = StrokeCap.round
          ..style = PaintingStyle.stroke;
        for (final m in path.computeMetrics()) {
          for (var d = 0.0; d < m.length; d += 10) {
            final t = m.getTangentForOffset(d);
            if (t != null) canvas.drawCircle(t.position, 1.6, paint..style = PaintingStyle.fill);
          }
        }
      } else {
        canvas.drawPath(path, Paint()
          ..color = c.surface
          ..strokeWidth = 9
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round);
        canvas.drawPath(path, Paint()
          ..color = _routeColor(r, c, dark)
          ..strokeWidth = 4.5
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round);
        final st = stitch;
        if (st != null && draw >= 1) {
          // A short gold stitch sewn along the line toward the client, fading in and out.
          for (final m in path.computeMetrics()) {
            final len = math.min(46.0, m.length * 0.3);
            final head = (m.length + len) * st;
            final seg = m.extractPath(math.max(0, head - len), math.min(m.length, head));
            final fade = math.sin(st * math.pi);
            canvas.drawPath(seg, Paint()
              ..color = c.accent.withValues(alpha: 0.9 * fade)
              ..strokeWidth = 2.2
              ..style = PaintingStyle.stroke
              ..strokeCap = StrokeCap.round);
          }
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _PlanPainter o) => true;
}

/* ================================================================== pins (shared visuals) */

/// A pin, optionally with its name chip underneath (the pin stays centred in the box, so the map anchor is right).
class _PinWithChip extends StatelessWidget {
  const _PinWithChip({required this.m, this.heading});
  final SwMarker m;
  final double? heading;
  @override
  Widget build(BuildContext context) {
    final pin = Center(child: MapPin(kind: m.kind, heading: heading, merged: m.merged));
    if (!m.chip || m.label == null) return pin;
    final c = context.sw;
    return Stack(clipBehavior: Clip.none, children: [
      pin,
      Positioned(
        left: 0,
        right: 0,
        top: 62 + (m.merged ? 26 : 18),
        child: Center(
          child: Container(
            constraints: const BoxConstraints(maxWidth: 176),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: BorderRadius.circular(SwRadius.full),
              border: Border.all(color: c.mapOffice.withValues(alpha: 0.6)),
              boxShadow: [BoxShadow(color: c.ink.withValues(alpha: 0.16), blurRadius: 8, offset: const Offset(0, 2))],
            ),
            child: Text(m.label!, maxLines: 1, overflow: TextOverflow.ellipsis, style: context.type.caption.copyWith(fontWeight: FontWeight.w700, color: c.ink, height: 1.2)),
          ),
        ),
      ),
    ]);
  }
}

class MapPin extends StatefulWidget {
  const MapPin({super.key, required this.kind, this.heading, this.merged = false});
  final PinKind kind;
  final double? heading;

  /// Rider is here: a blue ring around this (store / client) marker.
  final bool merged;
  @override
  State<MapPin> createState() => _MapPinState();
}

class _MapPinState extends State<MapPin> with SingleTickerProviderStateMixin {
  late final AnimationController _halo = AnimationController(vsync: this, duration: const Duration(milliseconds: 2200));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.kind == PinKind.client && !context.reduceMotion) {
      if (!_halo.isAnimating) _halo.repeat();
    } else {
      _halo.stop();
    }
  }

  @override
  void dispose() {
    _halo.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    final ring = [BoxShadow(color: c.ink.withValues(alpha: 0.28), blurRadius: 8, offset: const Offset(0, 2))];
    final pin = _pin(c, ring);
    if (!widget.merged || widget.kind == PinKind.rider) return pin;
    final d = widget.kind == PinKind.store ? 46.0 : 36.0;
    return Stack(alignment: Alignment.center, children: [
      Container(
        width: d,
        height: d,
        decoration: BoxDecoration(shape: BoxShape.circle, color: c.mapRider.withValues(alpha: 0.14), border: Border.all(color: c.mapRider, width: 3)),
      ),
      pin,
    ]);
  }

  Widget _pin(SwColors c, List<BoxShadow> ring) {
    return switch (widget.kind) {
      PinKind.client => Stack(alignment: Alignment.center, children: [
          AnimatedBuilder(
            animation: _halo,
            builder: (_, _) {
              final t = SwMotion.atelier.transform(_halo.value);
              return Opacity(opacity: (1 - t) * 0.55, child: Container(width: 14 + 34 * t, height: 14 + 34 * t, decoration: BoxDecoration(shape: BoxShape.circle, color: c.mapClient.withValues(alpha: 0.35))));
            },
          ),
          Container(width: 18, height: 18, decoration: BoxDecoration(shape: BoxShape.circle, color: c.mapClient, border: Border.all(color: c.mapRing, width: 3), boxShadow: ring)),
        ]),
      PinKind.rider => SizedBox(
          width: 40,
          height: 40,
          child: Stack(alignment: Alignment.center, children: [
            if (widget.heading != null)
              Transform.rotate(
                angle: widget.heading! * math.pi / 180,
                child: CustomPaint(size: const Size(40, 40), painter: _ArrowPainter(c.mapRider)),
              ),
            Container(width: 20, height: 20, decoration: BoxDecoration(shape: BoxShape.circle, color: c.mapRider, border: Border.all(color: c.mapRing, width: 3), boxShadow: ring)),
          ]),
        ),
      PinKind.store => Container(
          width: 30,
          height: 30,
          decoration: BoxDecoration(shape: BoxShape.circle, color: c.mapOffice, border: Border.all(color: c.mapRing, width: 3), boxShadow: ring),
          child: Icon(Ic.store, size: 14, color: c.mapRing),
        ),
    };
  }
}

class _ArrowPainter extends CustomPainter {
  _ArrowPainter(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size s) {
    final o = s.center(Offset.zero);
    canvas.drawPath(
      Path()
        ..moveTo(o.dx, o.dy - 19)
        ..lineTo(o.dx + 6, o.dy - 10)
        ..lineTo(o.dx, o.dy - 12.5)
        ..lineTo(o.dx - 6, o.dy - 10)
        ..close(),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(covariant _ArrowPainter o) => o.color != color;
}

/// Expanding radius rings centred in the visible map area while dispatch searches for a rider.
class _SearchRings extends StatefulWidget {
  const _SearchRings({required this.padding});
  final EdgeInsets padding;
  @override
  State<_SearchRings> createState() => _SearchRingsState();
}

class _SearchRingsState extends State<_SearchRings> with SingleTickerProviderStateMixin {
  late final AnimationController _a = AnimationController(vsync: this, duration: const Duration(milliseconds: 2600))..repeat();
  @override
  void dispose() {
    _a.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    return Padding(
      padding: widget.padding,
      child: AnimatedBuilder(
        animation: _a,
        builder: (_, _) => CustomPaint(painter: _RingsPainter(context.reduceMotion ? 0.4 : _a.value, c.accent)),
      ),
    );
  }
}

class _RingsPainter extends CustomPainter {
  _RingsPainter(this.t, this.color);
  final double t;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final o = size.center(Offset.zero);
    final maxR = size.shortestSide * 0.48;
    for (var i = 0; i < 3; i++) {
      final k = (t + i / 3) % 1;
      final e = SwMotion.atelier.transform(k);
      canvas.drawCircle(o, 16 + maxR * e, Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..color = color.withValues(alpha: (1 - e) * 0.7));
      canvas.drawCircle(o, 16 + maxR * e, Paint()..color = color.withValues(alpha: (1 - e) * 0.06));
    }
  }

  @override
  bool shouldRepaint(covariant _RingsPainter o) => o.t != t;
}
