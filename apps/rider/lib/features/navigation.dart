import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:go_router/go_router.dart';
import 'package:google_navigation_flutter/google_navigation_flutter.dart' as gnav;

import 'package:roj_flutter/brand/a_loader.dart';
import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/core/app_providers.dart';
import 'package:roj_flutter/core/geo.dart';
import 'package:roj_flutter/design/theme.dart';
import 'package:roj_flutter/l10n/strings.dart';
import 'package:roj_flutter/ui/kit.dart';
import 'package:roj_flutter/ui/sw_map.dart' show nativeMapsBuild, SwMap, SwMarker, SwRoute, PinKind;

import '../state/rider_state.dart';
import 'order.dart';

/// Maps §5 — in-app turn-by-turn with the Google Navigation SDK. Guidance (voice, lanes, speed limits, traffic-aware
/// rerouting) is the SDK's own UI; our order card floats on top. When the SDK can't start (web, unsupported device,
/// terms declined, project not enabled) keep the rider on the live route map with an optional external hand-off.

enum NavStart { started, termsDeclined, unavailable }

abstract class RiderNavigator {
  /// Shows the SDK terms if needed, then routes to [to] and starts guidance.
  Future<NavStart> start({required LatLngD to, required String title, required String termsTitle, required String company, required bool voice});
  Future<void> setVoice(bool on);
  Future<void> stop();

  /// The SDK reached the destination.
  Stream<void> get arrivals;
  Widget view({required bool dark});
}

/// The real navigator. Swapped for a fake in tests.
final riderNavigatorProvider = Provider<RiderNavigator>((ref) => GoogleRiderNavigator());

/// In-app navigation switched on in Admin → Settings → Rider app.
bool inAppNavigation(WidgetRef ref) => !(defaultTargetPlatform == TargetPlatform.android && const bool.fromEnvironment('MAPS_ONLY')) &&
    ref.read(configProvider).value?.obj('riderApp')?['inAppNavigation'] != false;

/// Tells the server how a leg is navigated (Maps quality dashboard) or that the SDK arrived. Best effort.
Future<void> reportNavigation(WidgetRef ref, String jobId, String event, String mode) async {
  try {
    await ref.read(apiProvider).post<Json>('/rider/jobs/$jobId/navigation', {'event': event, 'mode': mode});
  } on ApiException {
    // Never block a delivery on telemetry.
  }
}

/// "Open in Maps": the external hand-off, recorded as such.
Future<void> openExternalNavigation(WidgetRef ref, Json job, LatLngD to) async {
  final context = ref.context;
  final opened = await navigateTo(to, fallbackUrl: job.strN('navigationUrl'));
  if (!context.mounted) return;
  if (opened) {
    unawaited(reportNavigation(ref, job.str('id'), 'started', 'external'));
  } else {
    showSwToast(context, ref.s('rapp.nav.launchFailed'), error: true);
  }
}

class GoogleRiderNavigator implements RiderNavigator {
  final _arrivals = StreamController<void>.broadcast();
  StreamSubscription<gnav.OnArrivalEvent>? _sub;
  int _request = 0;

  Future<void> _waitForLocation() async {
    final ready = Completer<void>();
    final updates = await gnav.GoogleMapsNavigator.setRoadSnappedLocationUpdatedListener((_) {
      if (!ready.isCompleted) ready.complete();
    });
    try {
      await ready.future.timeout(const Duration(seconds: 20));
    } finally {
      await updates.cancel();
    }
  }

  @override
  Stream<void> get arrivals => _arrivals.stream;

  @override
  Future<NavStart> start({required LatLngD to, required String title, required String termsTitle, required String company, required bool voice}) async {
    if (kIsWeb || !(Platform.isAndroid || Platform.isIOS)) return NavStart.unavailable;
    // A build without MAPS_API_KEY has an empty key in the manifest: the SDK's native view would crash the app.
    if (!nativeMapsBuild) return NavStart.unavailable;
    final request = ++_request;
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return NavStart.unavailable;
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) permission = await Geolocator.requestPermission();
      if (permission != LocationPermission.always && permission != LocationPermission.whileInUse) return NavStart.unavailable;
      if (!await gnav.GoogleMapsNavigator.areTermsAccepted()) {
        if (!await gnav.GoogleMapsNavigator.showTermsAndConditionsDialog(termsTitle, company)) return NavStart.termsDeclined;
      }
      // Guidance keeps running in the SDK's foreground service when the app is swiped away mid-delivery.
      if (!await gnav.GoogleMapsNavigator.isInitialized()) {
        await gnav.GoogleMapsNavigator.initializeNavigationSession(taskRemovedBehavior: gnav.TaskRemovedBehavior.continueService);
      }
      if (request != _request) return NavStart.unavailable;
      // Geolocator permission alone does not mean the navigation engine has a road position.
      await _waitForLocation();
      if (request != _request) return NavStart.unavailable;
      _sub ??= gnav.GoogleMapsNavigator.setOnArrivalListener((_) => _arrivals.add(null));
      final status = await gnav.GoogleMapsNavigator.setDestinations(
        gnav.Destinations(
          waypoints: [gnav.NavigationWaypoint.withLatLngTarget(title: title, target: gnav.LatLng(latitude: to.lat, longitude: to.lng))],
          displayOptions: gnav.NavigationDisplayOptions(showDestinationMarkers: true),
        ),
      );
      if (request != _request || status != gnav.NavigationRouteStatus.statusOk) return NavStart.unavailable;
      await setVoice(voice);
      if (request != _request) return NavStart.unavailable;
      await gnav.GoogleMapsNavigator.startGuidance();
      return NavStart.started;
    } catch (e) {
      // Keep the live delivery map available when guidance cannot start.
      debugPrint('Navigation SDK could not start: $e');
      return NavStart.unavailable;
    }
  }

  @override
  Future<void> setVoice(bool on) async {
    try {
      // Spoken in the phone's language when the SDK has it; Swahili isn't offered, so those riders hear English.
      await gnav.GoogleMapsNavigator.setAudioGuidance(
        gnav.NavigationAudioGuidanceSettings(guidanceType: on ? gnav.NavigationAudioGuidanceType.alertsAndGuidance : gnav.NavigationAudioGuidanceType.alertsOnly),
      );
    } catch (_) {}
  }

  @override
  Future<void> stop() async {
    _request++;
    final sub = _sub;
    _sub = null;
    await sub?.cancel();
    try {
      if (!await gnav.GoogleMapsNavigator.isInitialized()) return;
      if (await gnav.GoogleMapsNavigator.isGuidanceRunning()) await gnav.GoogleMapsNavigator.stopGuidance();
      await gnav.GoogleMapsNavigator.clearDestinations();
    } catch (_) {}
  }

  @override
  Widget view({required bool dark}) => _GoogleNavView(dark: dark);
}

class _GoogleNavView extends StatefulWidget {
  const _GoogleNavView({required this.dark});
  final bool dark;
  @override
  State<_GoogleNavView> createState() => _GoogleNavViewState();
}

class _GoogleNavViewState extends State<_GoogleNavView> {
  gnav.GoogleNavigationViewController? _c;

  static gnav.NavigationForceNightMode _night(bool dark) => dark ? gnav.NavigationForceNightMode.forceNight : gnav.NavigationForceNightMode.forceDay;

  @override
  void didUpdateWidget(_GoogleNavView old) {
    super.didUpdateWidget(old);
    // Night mode follows our theme, not the time of day.
    if (old.dark != widget.dark) _c?.setForceNightMode(_night(widget.dark));
  }

  @override
  Widget build(BuildContext context) => gnav.GoogleMapsNavigationView(
    initialForceNightMode: _night(widget.dark),
    initialNavigationUIEnabledPreference: gnav.NavigationUIEnabledPreference.automatic,
    onViewCreated: (c) {
      _c = c;
      c.setSpeedLimitIconEnabled(true);
      c.setTrafficIncidentCardsEnabled(true);
      c.setTrafficPromptsEnabled(true);
    },
  );
}

/* ================================================================== screen */

class NavigationScreen extends ConsumerStatefulWidget {
  const NavigationScreen({super.key, required this.jobId});
  final String jobId;
  @override
  ConsumerState<NavigationScreen> createState() => _NavigationScreenState();
}

class _NavigationScreenState extends ConsumerState<NavigationScreen> {
  String? _leg;
  bool _starting = true;
  // The SDK's view is created only once a session is up (terms accepted, navigator ready), as in the plugin's own
  // sample: creating it earlier lets the native Maps/Navigation view start before the SDK owns Maps initialisation.
  bool _viewReady = false;
  bool _cardOpen = false;
  bool _leaving = false;
  late bool _voice;
  StreamSubscription<void>? _arrivals;
  // Kept in a field: dispose() must not touch ref.
  late final RiderNavigator _nav = ref.read(riderNavigatorProvider);

  static String legOf(String status) => const {'ACCEPTED', 'STARTED', 'AT_STORE'}.contains(status) ? 'to_store' : 'to_client';

  @override
  void initState() {
    super.initState();
    _voice = ref.read(configProvider).value?.obj('riderApp')?['navigationVoice'] != false;
    _arrivals = _nav.arrivals.listen((_) {
      if (_leg == 'to_client') unawaited(reportNavigation(ref, widget.jobId, 'arrived', 'in_app'));
    });
  }

  @override
  void dispose() {
    _arrivals?.cancel();
    if (_viewReady || _starting) unawaited(_nav.stop());
    super.dispose();
  }

  Future<void> _route(Json job) async {
    final s = ref.s;
    final leg = legOf(job.str('status'));
    _leg = leg;
    final place = leg == 'to_store' ? job.obj('store') : job.obj('dropoff');
    final to = LatLngD.fromJson(place?['location']);
    if (to == null) return _leave();
    setState(() => _starting = true);
    final r = !inAppNavigation(ref) ? NavStart.unavailable : await _nav.start(
      to: to,
      title: leg == 'to_store' ? (job.obj('store')?.str('name') ?? '') : (job.obj('customer')?.str('firstName') ?? ''),
      termsTitle: s('rapp.nav.termsTitle'),
      company: ref.read(configProvider).value?.obj('branding')?.str('storeName', 'Room Of Jeans') ?? 'Room Of Jeans',
      voice: _voice,
    );
    if (!mounted || _leaving || leg != _leg) {
      if (!mounted || _leaving) await _nav.stop();
      return;
    }
    if (r != NavStart.started) {
      setState(() {
        _starting = false;
        _viewReady = false;
        _cardOpen = true;
      });
      if (inAppNavigation(ref)) {
        showSwToast(context, s(r == NavStart.termsDeclined ? 'rapp.nav.termsDeclined' : 'rapp.nav.unavailable'));
        await _nav.stop();
      }
      return;
    }
    setState(() {
      _starting = false;
      _viewReady = true;
    });
    unawaited(reportNavigation(ref, widget.jobId, 'started', 'in_app'));
  }

  Future<void> _leave() async {
    if (_leaving) return;
    _leaving = true;
    if (mounted && context.canPop()) context.pop();
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.s;
    final c = context.sw;
    final state = ref.watch(riderProvider);
    if (state.isLoading && !state.hasValue) return const Scaffold(body: Center(child: ALoader()));
    final job = state.value?.job(widget.jobId);
    final status = job?.str('status') ?? '';
    // At the door (ARRIVED) the hand-over happens on the order screen; a finished or released job ends guidance.
    if (job == null || const {'ARRIVED', 'COMPLETED', 'CANCELLED'}.contains(status)) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _leave());
      return const Scaffold(body: SizedBox.shrink());
    }
    // A new leg (picked up → the customer): route again without leaving the screen.
    if (_leg != legOf(status) && !_leaving) {
      _leg = legOf(status);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_leaving && _leg == legOf(status)) unawaited(_route(job));
      });
    }
    final toStore = _leg == 'to_store';
    final place = toStore ? job.obj('store') : job.obj('dropoff');
    final to = LatLngD.fromJson(place?['location']);
    final title = toStore ? s('rapp.order.toStore', {'store': job.obj('store')?.str('name') ?? ''}) : s('rapp.order.toCustomer', {'name': job.obj('customer')?.str('firstName') ?? ''});
    return Scaffold(
        body: Stack(
          children: [
            if (_viewReady) Positioned.fill(child: KeyedSubtree(key: const ValueKey('nav-view'), child: _nav.view(dark: context.isDark))),
            if (!_starting && !_viewReady && to != null)
              Positioned.fill(
                child: _RoutePreview(job: job, to: to, toStore: toStore, rider: state.requireValue, expanded: _cardOpen),
              ),
            if (_starting)
              Positioned.fill(
                child: ColoredBox(
                  color: c.canvas,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const ALoader(size: ALoaderSize.lg),
                      const SizedBox(height: SwSpace.s4),
                      Text(s('rapp.nav.starting'), style: context.type.bodyM.copyWith(color: c.muted)),
                    ],
                  ),
                ),
              ),
            // The "Order arrived — call…" banner still comes from the server rule.
            Positioned(top: context.safe.top + SwSpace.s3, left: SwSpace.s3, right: SwSpace.s3, child: const ArrivalBanner()),
            Positioned(
              left: SwSpace.s3,
              right: SwSpace.s3,
              bottom: SwSpace.s3 + context.safe.bottom,
              child: _NavCard(
                job: job,
                title: title,
                open: _cardOpen,
                voice: _voice,
                onToggle: () => setState(() => _cardOpen = !_cardOpen),
                onVoice: !_viewReady ? null : () {
                  setState(() => _voice = !_voice);
                  unawaited(_nav.setVoice(_voice));
                },
                onExternal: to == null ? null : () => openExternalNavigation(ref, job, to),
                onExit: _leave,
              ),
            ),
          ],
        ),
    );
  }
}

/// Our order card over the guidance view: one line folded, the next step and the actions open.
class _NavCard extends StatelessWidget {
  const _NavCard({
    required this.job,
    required this.title,
    required this.open,
    required this.voice,
    required this.onToggle,
    required this.onVoice,
    required this.onExternal,
    required this.onExit,
  });
  final Json job;
  final String title;
  final bool open;
  final bool voice;
  final VoidCallback onToggle;
  final VoidCallback? onVoice;
  final VoidCallback? onExternal;
  final VoidCallback onExit;

  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    return Consumer(
      builder: (context, ref, _) {
        final s = ref.s;
        return Material(
          key: const ValueKey('nav-card'),
          type: MaterialType.transparency,
          child: Container(
            decoration: BoxDecoration(
              color: c.surface,
              border: Border.all(color: c.hairline),
              borderRadius: BorderRadius.circular(SwRadius.lg),
              boxShadow: [BoxShadow(color: c.ink.withValues(alpha: 0.18), blurRadius: 32, offset: const Offset(0, 8))],
            ),
            padding: const EdgeInsets.fromLTRB(SwSpace.s4, SwSpace.s2, SwSpace.s2, SwSpace.s3),
            child: AnimatedSize(
              duration: context.reduceMotion ? Duration.zero : SwMotion.base,
              curve: SwMotion.atelier,
              alignment: Alignment.bottomCenter,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Expanded(child: Text(title, style: context.type.titleS)),
                      SwIconButton(
                        key: const ValueKey('nav-card-toggle'),
                        icon: open ? Ic.chevronDown : Ic.chevronUp,
                        semanticLabel: open ? s('rapp.nav.hideOrder') : s('rapp.nav.showOrder'),
                        onPressed: onToggle,
                      ),
                    ],
                  ),
                  if (open) ...[
                    Padding(
                      padding: const EdgeInsets.only(right: SwSpace.s2, top: SwSpace.s1),
                      child: JobPrimaryAction(job: job, onDone: () {}, inNavigation: true),
                    ),
                    const SizedBox(height: SwSpace.s3),
                    Row(
                      children: [
                        Expanded(
                          child: SwButton(
                            key: const ValueKey('open-in-maps'),
                            label: s('rapp.nav.openInMaps'),
                            icon: Ic.externalLink,
                            variant: SwButtonVariant.secondary,
                            onPressed: onExternal,
                          ),
                        ),
                        const SizedBox(width: SwSpace.s2),
                        if (onVoice != null) SwIconButton(
                          key: const ValueKey('nav-voice'),
                          icon: voice ? Ic.volume2 : Ic.volumeX,
                          semanticLabel: voice ? s('rapp.nav.voiceOff') : s('rapp.nav.voiceOn'),
                          filled: true,
                          onPressed: onVoice,
                        ),
                        const SizedBox(width: SwSpace.s2),
                        SwIconButton(key: const ValueKey('nav-exit'), icon: Ic.x, semanticLabel: s('rapp.nav.exit'), filled: true, onPressed: onExit),
                        const SizedBox(width: SwSpace.s2),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}


/// Keep the rider and current destination visible even if guided navigation is unavailable.
class _RoutePreview extends StatelessWidget {
  const _RoutePreview({required this.job, required this.to, required this.toStore, required this.rider, required this.expanded});

  final Json job;
  final LatLngD to;
  final RiderState rider;
  final bool toStore, expanded;

  @override
  Widget build(BuildContext context) {
    final here = rider.here;
    final leg = toStore ? 'to_store' : 'to_client';
    final points = job.str('routeLeg') == leg ? decodePolyline(job.strN('route')) : <LatLngD>[];
    final (done, ahead) = splitRoute(points, here);
    return SwMap(
      key: const ValueKey('nav-preview'),
      fitKey: (leg, job.strN('route'), expanded, here != null),
      padding: EdgeInsets.only(top: context.safe.top + 48, bottom: context.safe.bottom + (expanded ? 232 : 96)),
      traffic: true,
      markers: [
        SwMarker('destination', toStore ? PinKind.store : PinKind.client, to),
        if (here != null) SwMarker('rider', PinKind.rider, here, heading: rider.heading),
      ],
      routes: [
        if (done.length > 1) SwRoute('done', done, faded: true),
        if (ahead.length > 1) SwRoute('remaining', ahead),
      ],
    );
  }
}
