import 'dart:async';
import 'dart:io';

import 'package:battery_plus/battery_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener, AppLifecycleState, WidgetsBinding;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/core/app_providers.dart';
import 'package:roj_flutter/core/geo.dart';
import 'package:roj_flutter/core/location.dart';
import 'package:roj_flutter/core/realtime.dart';
import 'package:roj_flutter/l10n/strings.dart';

import 'app_state.dart';
import 'location_sender.dart';
import 'location_watch.dart';

bool get _testing => !kIsWeb && Platform.environment['FLUTTER_TEST'] == 'true';

/// Everything Home and the order screen show: the rider (profile, today), the stores, every job assigned to them,
/// a pending offer (automatic dispatch) and where they are.
class RiderState {
  const RiderState({required this.me, this.jobs = const [], this.offer, this.here, this.heading, this.fresh = const {}, this.justCompleted});
  final Json me;
  final List<Json> jobs;
  final Json? offer, justCompleted;
  final LatLngD? here;
  final double? heading;

  /// Job ids that arrived in realtime and haven't been opened yet (their cards slide in with a gold edge).
  final Set<String> fresh;

  Json get rider => me.obj('rider') ?? const {};
  bool get online => rider.str('presence', 'OFFLINE') != 'OFFLINE';
  List<Json> get stores => me.list('stores');
  String get currency => rider.str('currency', 'TZS');
  Json? job(String id) => jobs.where((j) => j.str('id') == id).firstOrNull;

  /// Maps §4: the optimised stops while holding several orders (pickups and drop-offs in order); empty otherwise.
  List<Json> get planStops => me.obj('plan')?.list('stops') ?? const [];

  /// Representative order for the foreground notification. Tracking covers every started job.
  Json? get active => jobs.where((j) => j.str('status') != 'ACCEPTED').firstOrNull ?? jobs.firstOrNull;

  RiderState copy({Json? me, List<Json>? jobs, Object? offer = _keep, LatLngD? here, double? heading, Set<String>? fresh, Object? justCompleted = _keep}) =>
      RiderState(
        me: me ?? this.me,
        jobs: jobs ?? this.jobs,
        offer: identical(offer, _keep) ? this.offer : offer as Json?,
        here: here ?? this.here,
        heading: heading ?? this.heading,
        fresh: fresh ?? this.fresh,
        justCompleted: identical(justCompleted, _keep) ? this.justCompleted : justCompleted as Json?,
      );
}

const _keep = Object();

final riderProvider = sessionScoped(AsyncNotifierProvider<RiderNotifier, RiderState>(RiderNotifier.new));

/// The job the server marked ARRIVED (or the rider did by hand): the arrival banner shows until dismissed or completed.
final arrivalProvider = sessionScoped(NotifierProvider<ArrivalNotifier, Json?>(ArrivalNotifier.new));

class ArrivalNotifier extends Notifier<Json?> {
  @override
  Json? build() => null;
  void show(Json job) {
    if (state?.str('id') == job.str('id')) return;
    state = job;
    HapticFeedback.heavyImpact();
    ref.read(assignmentAlertProvider).play();
  }

  void dismiss() => state = null;
}

class RiderNotifier extends AsyncNotifier<RiderState> {
  StreamSubscription<LocFix>? _loc;
  StreamSubscription<RtEvent>? _rt;
  StreamSubscription<bool>? _conn;
  Timer? _flushTimer, _batteryTimer;
  int _refreshVersion = 0;
  bool _polling = false;
  LocationSender? _sender;
  double? _battery;
  String _trackingFor = '';

  /// Starts (or restarts) the OS location stream for the current sharing session.
  void Function()? _listen;

  /// The stream ended with an error (permission withdrawn, Location switched off…): the 10 s tick and app resume
  /// restart it once access is back, instead of staying silent for good.
  bool _streamDown = false;
  DateTime? _lastOsFix, _lastRestart;
  bool _probing = false;
  AppLifecycleListener? _life;

  /// Standing still the OS sends nothing (distance filter); after this long a one-shot fix proves location works.
  static const probeAfter = Duration(seconds: 25);

  Api get _api => ref.read(apiProvider);
  Realtime get _realtime => ref.read(realtimeProvider);

  @override
  Future<RiderState> build() async {
    ref.onDispose(_stopTracking);
    // Back from Settings (or any return to the app): pick up a permission the rider just granted.
    _life = AppLifecycleListener(onResume: () {
      unawaited(recoverTracking());
      refresh().ignore();
    });
    ref.onDispose(() => _life?.dispose());
    ref.onDispose(() {
      _rt?.cancel();
      _conn?.cancel();
    });
    final me = await _api.get<Json>('/rider/me');
    final st = RiderState(me: me, jobs: _jobsOf(me), offer: me.obj('pendingOffer'));
    final rt = _realtime..ensure();
    // A disconnected socket must not leave an open app with a stale job list.
    final fallback = Timer.periodic(const Duration(seconds: 20), (_) {
      if (rt.isConnected || _polling || WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;
      _polling = true;
      refresh().whenComplete(() => _polling = false).ignore();
    });
    ref.onDispose(fallback.cancel);
    _rt = rt.events.listen(_onEvent);
    _conn = rt.connected.listen((up) {
      if (up) {
        _sender?.flush();
        refresh().ignore(); // events may have been missed while the socket was down
      }
    });
    // Sharing starts after the first frame has the state.
    Future.microtask(_syncTracking);
    return st;
  }

  static List<Json> _jobsOf(Json me) {
    final jobs = me.list('jobs');
    if (jobs.isNotEmpty) return jobs;
    final a = me.obj('activeJob');
    return a == null ? const [] : [a];
  }

  RiderState get _s => state.requireValue;

  Future<void> refresh({bool notifyNew = true}) async {
    final version = ++_refreshVersion;
    final me = await _api.get<Json>('/rider/me');
    if (!ref.mounted || version != _refreshVersion) return;
    final s = state.value;
    if (s == null) return;
    final jobs = _jobsOf(me);
    final ids = jobs.map((j) => j.str('id')).where((id) => id.isNotEmpty).toSet();
    final added = ids.where((id) => s.job(id) == null).toSet();
    state = AsyncData(s.copy(me: me, jobs: jobs, fresh: {...s.fresh.intersection(ids), ...added}, offer: me.obj('pendingOffer')));
    if (notifyNew && added.isNotEmpty) ref.read(assignmentAlertProvider).play();
    _syncTracking();
  }

  void _onEvent(RtEvent e) {
    final s = state.value;
    if (s == null) return;
    final jobId = e['jobId']?.toString();
    switch (e['type']) {
      case 'job.assigned':
        final job = e['job'] is Map ? Map<String, dynamic>.from(e['job'] as Map) : null;
        if (job != null && s.job(job.str('id')) == null) {
          state = AsyncData(s.copy(jobs: [...s.jobs, job], offer: null, fresh: {...s.fresh, job.str('id')}));
          ref.read(assignmentAlertProvider).play();
        }
        // A single alert covers all jobs returned by the assignment refresh.
        refresh(notifyNew: job == null).ignore();
      case 'job.location_lost':
        // M10 §5: the server hasn't had a fix for a minute — warn even if the OS thinks it's sending.
        ref.read(locationWatchProvider.notifier).serverLost();
      case 'rider.plan':
        // Maps §4: the optimised order of this rider's stops changed.
        state = AsyncData(s.copy(me: {...s.me, 'plan': e['plan'] ?? const <String, dynamic>{}}));
      case 'job.offer':
        ref.read(assignmentAlertProvider).play();
        state = AsyncData(s.copy(offer: Map<String, dynamic>.from(e['offer'] as Map)));
      case 'job.offer_expired' || 'job.offer_taken':
        if (s.offer?['id'] == e['offerId']) state = AsyncData(s.copy(offer: null));
      case 'job.route':
        if (jobId != null && s.job(jobId) != null) {
          _patchJob(jobId, {'route': e['polyline'], 'routeLeg': e['routeLeg'], 'routeTraffic': e['traffic'] ?? const [], if (e['etaSeconds'] != null) 'etaSeconds': e['etaSeconds']});
        }
      case 'job.arrived':
        if (jobId != null) {
          _patchJob(jobId, {'status': 'ARRIVED'});
          final j = state.value?.job(jobId);
          if (j != null) ref.read(arrivalProvider.notifier).show(j);
        }
        refresh().ignore();
      case 'job.cancelled' || 'job.reassigned':
        if (jobId != null) state = AsyncData(s.copy(jobs: s.jobs.where((j) => j.str('id') != jobId).toList()));
        if (ref.read(arrivalProvider)?.str('id') == jobId) ref.read(arrivalProvider.notifier).dismiss();
        refresh().ignore();
      case 'job.status' || 'job.started' || 'job.completed':
        if (jobId != null && e['status'] != null) _patchJob(jobId, {'status': e['status']});
        refresh().ignore();
    }
  }

  void _patchJob(String id, Json patch) {
    final s = state.value;
    if (s == null) return;
    state = AsyncData(
      s.copy(
        jobs: [
          for (final j in s.jobs) j.str('id') == id ? {...j, ...patch} : j,
        ],
      ),
    );
  }

  void markSeen(String id) {
    final s = state.value;
    if (s == null || !s.fresh.contains(id)) return;
    state = AsyncData(s.copy(fresh: {...s.fresh}..remove(id)));
  }

  /* ---------------------------------------------------------------- presence + location */

  /// Returns a strings key when going online isn't possible (location off / denied).
  Future<String?> setOnline(bool on) async {
    final loc = ref.read(locationServiceProvider);
    if (on) {
      var p = await loc.permission();
      if (p == LocPermission.serviceOff && await loc.turnOnServices()) p = await loc.permission();
      if (p == LocPermission.denied || p == LocPermission.unknown) p = await loc.request();
      if (p == LocPermission.deniedForever) {
        // "Don't ask again": Android shows no dialog any more, only the app's settings page can grant it.
        await loc.openSettings();
        return 'rider.locationNeeded';
      }
      if (p != LocPermission.granted) return p == LocPermission.serviceOff ? 'rapp.locationOff.title' : 'rider.locationNeeded';
      // Approximate location (Android 12+ / iOS 14+) is kilometres-blurred: useless for arrival and handover.
      if (await loc.isApproximate() && !await loc.requestPrecise()) return 'rapp.precise.needed';
      LatLngD? here;
      try {
        await for (final f in loc.fixes()) {
          here = f.point;
        }
      } catch (_) {
        // A stream hiccup (GPS warming up, provider switching): fall through to a one-shot fix.
      }
      if (here == null) {
        try {
          here = (await loc.currentFix(timeLimit: const Duration(seconds: 20)))?.point;
        } catch (_) {}
      }
      if (here == null) return 'rider.locationNeeded';
      final r = await _api.post<Json>('/rider/presence', {'online': true, 'lat': here.lat, 'lng': here.lng});
      state = AsyncData(_s.copy(me: {..._s.me, 'rider': r}, here: here));
    } else {
      final r = await _api.post<Json>('/rider/presence', {'online': false});
      state = AsyncData(_s.copy(me: {..._s.me, 'rider': r}));
    }
    HapticFeedback.mediumImpact();
    _syncTracking();
    unawaited(reportAppState(ref));
    return null;
  }

  /// Share location while Online or holding a job; stop everything otherwise. Restarts when the notification text
  /// changes (online ↔ sharing for an order).
  void _syncTracking() {
    final s = state.value;
    if (s == null) return;
    final active = s.active;
    final want = s.online || active != null;
    final key = !want ? '' : (active != null ? 'job:${active.str('orderNumber')}' : 'online');
    if (key == _trackingFor) return;
    _stopTracking();
    _trackingFor = key;
    if (!want) return;
    final str = S(ref.read(localeProvider));
    final cfg = ref.read(configProvider).value?.obj('delivery_dispatch') ?? const {};
    final moving = Duration(seconds: cfg.integer('locationIntervalMovingSeconds', 3).clamp(2, 3));
    final idle = Duration(seconds: cfg.integer('locationIntervalIdleSeconds', 15));
    _sender = LocationSender(
      sendSocket: _realtime.sendLocation,
      postBatch: (pts) => _api.post<Json>('/rider/location', {'points': pts}),
      moving: moving,
      idle: idle,
    );
    final title = str('rapp.name');
    final text = active != null ? str('rapp.fgs.order', {'number': active.str('orderNumber')}) : str('rapp.fgs.online');
    _listen = () {
      _loc?.cancel();
      _streamDown = false;
      _loc = ref
          .read(locationServiceProvider)
          .track(notificationTitle: title, notificationText: text, distanceFilter: LocationSender.distanceFilter, interval: moving)
          .listen(_onOsFix, onError: (_) => _streamFailed(), cancelOnError: true);
    };
    _lastOsFix = DateTime.now();
    _listen!();
    _flushTimer = Timer.periodic(const Duration(seconds: 10), (_) => unawaited(_tick()));
    ref.read(locationWatchProvider.notifier).started(forJob: active != null);
    _readBattery();
    _batteryTimer = Timer.periodic(const Duration(minutes: 1), (_) => _readBattery());
  }

  Future<void> _readBattery() async {
    if (_testing) return;
    try {
      _battery = (await Battery().batteryLevel) / 100;
    } catch (_) {}
  }

  void _stopTracking() {
    _loc?.cancel();
    _loc = null;
    _listen = null;
    _streamDown = false;
    _lastOsFix = null;
    _flushTimer?.cancel();
    _batteryTimer?.cancel();
    _sender?.flush();
    _sender = null;
    _trackingFor = '';
    try {
      ref.read(locationWatchProvider.notifier).stopped();
    } catch (_) {
      // Disposing: the watch goes with the session.
    }
  }

  void _onOsFix(LocFix f) {
    _lastOsFix = DateTime.now();
    _onFix(f);
  }

  /// The OS stream errored (and closed). In the foreground, ask for access again right away; otherwise the tick
  /// retries quietly and the resume listener asks when the rider is back.
  void _streamFailed() {
    _loc = null;
    _streamDown = true;
    final fg = WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    unawaited(recoverTracking(ask: fg));
  }

  /// Every 10 s while sharing: restart a broken stream; standing still, take a one-shot fix so the watchdog (and the
  /// server's 60 s rule) knows location still works; else re-send the last fix / flush the queue.
  Future<void> _tick() async {
    if (_listen == null) return;
    if (_streamDown) {
      await recoverTracking(ask: false);
      return;
    }
    final since = _lastOsFix;
    if (!_probing && since != null && DateTime.now().difference(since) > probeAfter) {
      _probing = true;
      try {
        final f = await ref.read(locationServiceProvider).currentFix();
        if (f != null && _listen != null) {
          _lastOsFix = DateTime.now();
          _onFix(f);
        }
      } catch (_) {
        // Permission withdrawn or Location switched off since the stream started.
        if (_listen != null) _streamFailed();
      } finally {
        _probing = false;
      }
    }
    if (!(_sender?.keepAlive() ?? false)) _sender?.flush();
  }

  /// While Online or holding a job and the location stream isn't running: if access is back, start it again.
  /// [ask] shows the permission dialog when access isn't granted (only in the foreground).
  Future<void> recoverTracking({bool ask = true}) async {
    final s = state.value;
    if (s == null || !(s.online || s.active != null)) return;
    if (_listen != null && !_streamDown) return;
    final loc = ref.read(locationServiceProvider);
    var p = await loc.permission();
    if (ask && (p == LocPermission.denied || p == LocPermission.unknown)) p = await loc.request();
    if (p != LocPermission.granted) return;
    if (_listen == null) {
      _trackingFor = '';
      _syncTracking();
    } else if (_streamDown) {
      // A stream that fails again at once (with access granted) retries on the next tick, not in a tight loop.
      final last = _lastRestart;
      if (last != null && DateTime.now().difference(last) < const Duration(seconds: 8)) return;
      _lastRestart = _lastOsFix = DateTime.now();
      _listen!();
    }
  }

  void _onFix(LocFix f) {
    final s = state.value;
    if (s != null) state = AsyncData(s.copy(here: f.point, heading: f.heading));
    ref.read(locationWatchProvider.notifier).fix();
    _sender?.onFix(f, battery: _battery);
  }

  /* ---------------------------------------------------------------- offers + job steps */

  Future<void> accept(int offerId) async {
    final r = await _api.post<Json>('/rider/offers/$offerId/accept');
    HapticFeedback.heavyImpact();
    final job = r.obj('job');
    state = AsyncData(_s.copy(jobs: [..._s.jobs.where((j) => j.str('id') != job?.str('id')), ?job], offer: null));
    _syncTracking();
  }

  Future<void> decline(int offerId, [String reason = '']) async {
    try {
      await _api.post<Json>('/rider/offers/$offerId/decline', {'reason': reason});
    } finally {
      state = AsyncData(_s.copy(offer: null));
    }
  }

  void offerExpired() {
    if (state.value?.offer != null) state = AsyncData(_s.copy(offer: null));
  }

  /// One step of a job. Returns the updated job (COMPLETED jobs leave the list and show the celebration).
  Future<Json> step(String jobId, String step, {String? pin, bool cashCollected = false, String? photoId}) async {
    final here = state.value?.here;
    final path = '/rider/jobs/$jobId';
    late final Json r;
    try {
      r = await _api.post<Json>(path, {
        'step': step,
        'pin': ?pin,
        if (cashCollected) 'cashCollected': true,
        'photoMediaId': ?photoId,
        if (here != null) 'lat': here.lat,
        if (here != null) 'lng': here.lng,
      });
    } on ApiException catch (error) {
      // Older servers reject the tap if GPS arrived first. Verify the assigned job.
      if (step != 'ARRIVED' || error.code != 'invalid_transition') rethrow;
      final current = await _api.get<Json>(path);
      if (current.str('status') != 'ARRIVED') rethrow;
      r = current;
    }
    HapticFeedback.mediumImpact();
    if (r.str('status') == 'COMPLETED') {
      if (ref.read(arrivalProvider)?.str('id') == jobId) ref.read(arrivalProvider.notifier).dismiss();
      state = AsyncData(_s.copy(jobs: _s.jobs.where((j) => j.str('id') != jobId).toList(), justCompleted: r));
      unawaited(refresh());
    } else {
      state = AsyncData(_s.copy(jobs: [for (final j in _s.jobs) j.str('id') == jobId ? r : j]));
      if (r.str('status') == 'ARRIVED') ref.read(arrivalProvider.notifier).show(r);
    }
    _syncTracking();
    return r;
  }

  Future<void> release(String jobId, String reason) async {
    await _api.post<Json>('/rider/jobs/$jobId', {'release': reason});
    state = AsyncData(_s.copy(jobs: _s.jobs.where((j) => j.str('id') != jobId).toList()));
    unawaited(refresh());
  }

  void dismissCompleted() => state = AsyncData(_s.copy(justCompleted: null));
}

/// History (`?status=` all | completed | cancelled | released).
final historyProvider = FutureProvider.autoDispose.family<Json, String>(
  (ref, status) => ref.read(apiProvider).get<Json>('/rider/history', query: {'status': status.isEmpty ? null : status}),
);

final jobDetailProvider = FutureProvider.autoDispose.family<Json, String>((ref, id) => ref.read(apiProvider).get<Json>('/rider/jobs/$id'));

final jobRouteProvider = FutureProvider.autoDispose.family<Json, String>((ref, id) => ref.read(apiProvider).get<Json>('/rider/jobs/$id/route'));

final documentsProvider = FutureProvider.autoDispose<Json>((ref) => ref.read(apiProvider).get<Json>('/rider/documents'));
