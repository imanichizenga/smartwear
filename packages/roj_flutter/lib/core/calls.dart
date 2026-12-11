import 'dart:async';
import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_callkit_incoming/entities/entities.dart';
import 'package:flutter_callkit_incoming/flutter_callkit_incoming.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:url_launcher/url_launcher.dart';

import 'api.dart';
import 'app_providers.dart';
import 'realtime.dart';

/// Milestone 7 — in-app voice calls for an order (customer ↔ rider ↔ Room Of Jeans), with the phone's dialer as
/// the fallback.
///
///  * `POST /calls {orderId, to}` → the server checks both people are on the active order and returns a short-lived
///    LiveKit room token (`join`), or — when calls are disabled or the person chose "Phone call" — a `tel` number
///    and logs a native call.
///  * Signalling arrives on the realtime socket: `call.ringing` / `accepted` / `declined` / `ended` / `missed`.
///    A phone that isn't connected is woken by a high-priority push and shows the native incoming-call UI
///    (Android full-screen intent / ConnectionService, iOS CallKit) through flutter_callkit_incoming.
///  * The [CallController] owns one call at a time; [CallHost] (ui/call.dart) draws it above every screen.

/// This app's side in a call: the shopping app is the customer, the Rider app overrides this with `rider`.
final callRoleProvider = Provider<String>((ref) => 'customer');

/// Opens the dialer (tests replace it).
final dialerProvider = Provider<Future<void> Function(String phone)>((ref) => (phone) async {
  await launchUrl(Uri(scheme: 'tel', path: phone));
});

/// Whether in-app calls are switched on (Settings → In-app calls → LiveKit). Off → call buttons open the dialer.
bool callsEnabled(Ref ref) => ref.read(configProvider).value?.obj('calls')?.str('provider') == 'livekit';

// ---------------------------------------------------------------- media engine
abstract class CallEngine {
  /// `remoteLeft` (the other person hung up / dropped), `disconnected` (we lost the room).
  Stream<String> get events;
  Future<void> connect(String url, String token);
  Future<void> setMuted(bool muted);
  Future<void> setSpeaker(bool on);
  Future<void> disconnect();
}

/// LiveKit over WebRTC: audio only, the microphone published on connect.
class LiveKitCallEngine implements CallEngine {
  lk.Room? _room;
  lk.EventsListener<lk.RoomEvent>? _listener;
  final _events = StreamController<String>.broadcast();
  bool _leaving = false;

  @override
  Stream<String> get events => _events.stream;

  @override
  Future<void> connect(String url, String token) async {
    final room = lk.Room(roomOptions: const lk.RoomOptions(adaptiveStream: false, dynacast: false));
    _room = room;
    _listener = room.createListener()
      ..on<lk.ParticipantDisconnectedEvent>((_) {
        if (room.remoteParticipants.isEmpty) _events.add('remoteLeft');
      })
      ..on<lk.RoomDisconnectedEvent>((_) {
        if (!_leaving) _events.add('disconnected');
      });
    await room.connect(url, token);
    await room.localParticipant?.setMicrophoneEnabled(true);
  }

  @override
  Future<void> setMuted(bool muted) async => _room?.localParticipant?.setMicrophoneEnabled(!muted);

  @override
  Future<void> setSpeaker(bool on) => lk.Hardware.instance.setSpeakerphoneOn(on);

  @override
  Future<void> disconnect() async {
    _leaving = true;
    await _listener?.dispose();
    await _room?.disconnect();
    await _room?.dispose();
    _room = null;
  }
}

final callEngineFactoryProvider = Provider<CallEngine Function()>((ref) => LiveKitCallEngine.new);

// ---------------------------------------------------------------- native incoming-call UI
/// The system's incoming-call screen (shown while the app isn't in front) and its actions.
abstract class NativeCallUi {
  /// ('accept' | 'decline' | 'end' | 'timeout', callId)
  Stream<(String, String)> get actions;
  Future<void> incoming({required String id, required String name, required String subtitle, required Map<String, dynamic> extra});
  Future<void> connected(String id);
  Future<void> end(String id);
}

CallKitParams _params({required String id, required String name, required String subtitle, Map<String, dynamic> extra = const {}, int ringSeconds = 30}) => CallKitParams(
  id: id,
  nameCaller: name,
  appName: 'Room Of Jeans',
  handle: subtitle,
  type: 0, // audio
  duration: ringSeconds * 1000,
  extra: extra,
  missedCallNotification: const NotificationParams(showNotification: true, isShowCallback: false, subtitle: 'Missed call'),
  android: const AndroidParams(textAccept: 'Accept', textDecline: 'Decline', isCustomNotification: true, isShowLogo: false, backgroundColor: '#14110F', actionColor: '#B8935A', textColor: '#F6F3EE', isShowFullLockedScreen: true, isImportant: true),
  ios: const IOSParams(handleType: 'generic', supportsVideo: false, audioSessionMode: 'voiceChat', audioSessionActive: true, configureAudioSession: true),
);

class CallKitNativeUi implements NativeCallUi {
  CallKitNativeUi() {
    FlutterCallkitIncoming.onEvent.listen((e) {
      final (String, String)? a = switch (e) {
        CallEventActionCallAccept(:final callKitParams) => ('accept', callKitParams.id),
        CallEventActionCallDecline(:final callKitParams) => ('decline', callKitParams.id),
        CallEventActionCallEnded(:final callKitParams) => ('end', callKitParams.id),
        CallEventActionCallTimeout(:final id) => ('timeout', id),
        _ => null,
      };
      if (a != null) _actions.add(a);
    });
    // Accepted from the lock screen before the app started: pick it up once the controller listens.
    FlutterCallkitIncoming.activeCalls().then((calls) {
      for (final c in calls) {
        if (c.isAccepted) Future<void>.delayed(const Duration(milliseconds: 300), () => _actions.add(('accept', c.id)));
      }
    }).ignore();
  }
  final _actions = StreamController<(String, String)>.broadcast();

  @override
  Stream<(String, String)> get actions => _actions.stream;

  @override
  Future<void> incoming({required String id, required String name, required String subtitle, required Map<String, dynamic> extra}) =>
      FlutterCallkitIncoming.showCallkitIncoming(_params(id: id, name: name, subtitle: subtitle, extra: extra));

  @override
  Future<void> connected(String id) => FlutterCallkitIncoming.setCallConnected(id);

  @override
  Future<void> end(String id) => FlutterCallkitIncoming.endCall(id);
}

bool get _testing => !kIsWeb && Platform.environment['FLUTTER_TEST'] == 'true';

final nativeCallUiProvider = Provider<NativeCallUi?>((ref) => _testing || kIsWeb ? null : CallKitNativeUi());

/// A push that arrives while the app is in the background or killed (`call.ringing` → the native incoming-call
/// screen; `call.missed` / ended → take it down). Call from the app's FirebaseMessaging background handler.
@pragma('vm:entry-point')
Future<void> showCallFromPush(Map<String, dynamic> data) async {
  final id = data['callId']?.toString();
  if (id == null || id.isEmpty) return;
  final type = data['type']?.toString();
  if (type == 'call.ringing') {
    await FlutterCallkitIncoming.showCallkitIncoming(_params(id: id, name: data['name']?.toString() ?? 'Room Of Jeans', subtitle: 'Order ${data['orderNumber'] ?? ''}'.trim(), extra: data));
  } else if (type == 'call.missed' || type == 'call.ended' || type == 'call.declined') {
    await FlutterCallkitIncoming.endCall(id);
  }
}

/// FirebaseMessaging background handler (registered by PushService.init): a ringing call's data-only push raises
/// the native incoming-call screen while the app is in the background or killed.
@pragma('vm:entry-point')
Future<void> callPushBackgroundHandler(RemoteMessage m) async {
  final type = m.data['type']?.toString() ?? '';
  if (!type.startsWith('call.')) return;
  await Firebase.initializeApp();
  await showCallFromPush(m.data);
}

// ---------------------------------------------------------------- state
enum CallPhase { idle, outgoing, incoming, connecting, active, ended }

/// `ended` · `declined` · `noAnswer` · `missed` · `failed` (offer the phone call) · `micDenied`
typedef CallOutcome = String;

@immutable
class CallState {
  const CallState({this.phase = CallPhase.idle, this.id, this.orderId, this.orderNumber = '', this.otherRole = 'customer', this.otherName = '', this.phone, this.muted = false, this.speaker = false, this.ringing = false, this.acceptedAt, this.outcome});
  final CallPhase phase;
  final String? id, orderId;
  final String orderNumber;
  final String otherRole, otherName;
  final String? phone;
  final bool muted, speaker;

  /// Outgoing: the other phone is ringing (the server has signalled it), vs still placing the call.
  final bool ringing;
  final DateTime? acceptedAt;
  final CallOutcome? outcome;

  bool get live => phase != CallPhase.idle && phase != CallPhase.ended;

  CallState copyWith({CallPhase? phase, String? id, String? orderId, String? orderNumber, String? otherRole, String? otherName, String? phone, bool? muted, bool? speaker, bool? ringing, DateTime? acceptedAt, CallOutcome? outcome}) => CallState(
    phase: phase ?? this.phase,
    id: id ?? this.id,
    orderId: orderId ?? this.orderId,
    orderNumber: orderNumber ?? this.orderNumber,
    otherRole: otherRole ?? this.otherRole,
    otherName: otherName ?? this.otherName,
    phone: phone ?? this.phone,
    muted: muted ?? this.muted,
    speaker: speaker ?? this.speaker,
    ringing: ringing ?? this.ringing,
    acceptedAt: acceptedAt ?? this.acceptedAt,
    outcome: outcome ?? this.outcome,
  );
}

class CallController extends Notifier<CallState> {
  CallEngine? _engine;
  StreamSubscription<String>? _engineSub;
  Timer? _ringTimer, _dismissTimer;
  bool _foreground = true;

  Api get _api => ref.read(apiProvider);
  String get _me => ref.read(callRoleProvider);

  @override
  CallState build() {
    final rt = ref.watch(realtimeProvider);
    final sub = rt.events.listen(_onEvent);
    final native = ref.watch(nativeCallUiProvider);
    final nsub = native?.actions.listen(_onNative);
    final life = AppLifecycleListener(onStateChange: (s) => _foreground = s == AppLifecycleState.resumed);
    ref.onDispose(() {
      sub.cancel();
      nsub?.cancel();
      life.dispose();
      _ringTimer?.cancel();
      _dismissTimer?.cancel();
      _engineSub?.cancel();
      _engine?.disconnect().ignore();
    });
    return const CallState();
  }

  int get _ringSeconds => ref.read(configProvider).value?.obj('calls')?.integer('ringTimeoutSeconds', 30) ?? 30;

  // ------------------------------------------------------------ starting
  /// Calls [to] about [orderId]. In-app when calls are on and [native] is false; otherwise the dialer (logged).
  /// Throws [ApiException] when the server refuses (not on the order, order over) — the caller shows it.
  Future<void> start({required String orderId, required String to, String name = '', String? phone, bool native = false}) async {
    if (state.live) return;
    _dismissTimer?.cancel();
    final inApp = !native && callsEnabled(ref);
    Json r;
    try {
      r = await _api.post<Json>('/calls', {'orderId': orderId, 'to': to, 'mode': inApp ? 'in_app' : 'native'});
    } on ApiException catch (e) {
      // Offline or the server is down: a phone call still works.
      if (!inApp && phone != null && (e.isNetwork || e.status >= 500)) return ref.read(dialerProvider)(phone);
      rethrow;
    }
    final other = r.obj('other') ?? const {};
    final tel = r.strN('tel') ?? other.strN('phone') ?? phone;
    final join = r.obj('join');
    if (r.str('mode') != 'in_app' || join == null) {
      if (tel != null) await ref.read(dialerProvider)(tel);
      return;
    }
    state = CallState(
      phase: CallPhase.outgoing,
      id: r.str('id'),
      orderId: orderId,
      orderNumber: r.str('orderNumber'),
      otherRole: other.str('role', to),
      otherName: other.str('name', name).isEmpty ? name : other.str('name', name),
      phone: tel,
    );
    _ringTimer = Timer(Duration(seconds: _ringSeconds + 2), () {
      if (state.phase == CallPhase.outgoing) end();
    });
    await _connect(join);
  }

  Future<void> _connect(Json join) async {
    final e = ref.read(callEngineFactoryProvider)();
    _engine = e;
    _engineSub = e.events.listen((ev) {
      if (ev == 'remoteLeft' && state.phase == CallPhase.active) end();
      if (ev == 'disconnected' && state.live) _failed('connect_lost');
    });
    try {
      await e.connect(join.str('url'), join.str('token'));
    } catch (err) {
      final mic = err.toString().toLowerCase().contains('permission');
      await _failed(mic ? 'mic_denied' : 'connect_failed', outcome: mic ? 'micDenied' : 'failed');
    }
  }

  // ------------------------------------------------------------ signalling
  void _onEvent(RtEvent e) {
    final type = e['type']?.toString() ?? '';
    if (!type.startsWith('call.')) return;
    final id = e['callId']?.toString();
    if (type == 'call.ringing') {
      final from = (e['from'] as Map?)?.cast<String, dynamic>() ?? const {};
      if (e['to'] == _me && !state.live && id != state.id) {
        _dismissTimer?.cancel();
        state = CallState(phase: CallPhase.incoming, id: id, orderId: e['orderId']?.toString(), orderNumber: e['orderNumber']?.toString() ?? '', otherRole: from['role']?.toString() ?? 'staff', otherName: from['name']?.toString() ?? '');
        _ringTimer?.cancel();
        _ringTimer = Timer(Duration(seconds: _ringSeconds + 5), () {
          if (state.phase == CallPhase.incoming) _settle('missed');
        });
        if (!_foreground) {
          ref.read(nativeCallUiProvider)?.incoming(id: id!, name: state.otherName, subtitle: 'Order ${state.orderNumber}', extra: e).ignore();
        }
      } else if (id == state.id && state.phase == CallPhase.outgoing) {
        state = state.copyWith(ringing: true);
      }
      return;
    }
    if (id == null || id != state.id) return;
    switch (type) {
      case 'call.accepted':
        if (state.phase == CallPhase.outgoing) {
          _ringTimer?.cancel();
          state = state.copyWith(phase: CallPhase.active, acceptedAt: DateTime.now());
        } else if (state.phase == CallPhase.incoming) {
          _settle(null); // answered on another of my devices
        }
      case 'call.declined':
        _settle('declined');
      case 'call.missed':
        _settle(state.phase == CallPhase.incoming ? 'missed' : 'noAnswer');
      case 'call.ended':
        if (state.live) _settle('ended');
    }
  }

  void _onNative((String, String) a) {
    final (action, id) = a;
    switch (action) {
      case 'accept':
        if (state.id != id) state = CallState(phase: CallPhase.incoming, id: id);
        accept();
      case 'decline':
        if (state.id == id) decline();
      case 'end':
        if (state.id == id && state.live) end();
    }
  }

  // ------------------------------------------------------------ actions
  Future<void> accept() async {
    final id = state.id;
    if (id == null || state.phase != CallPhase.incoming) return;
    _ringTimer?.cancel();
    state = state.copyWith(phase: CallPhase.connecting);
    Json r;
    try {
      r = await _api.post<Json>('/calls/$id/accept');
    } on ApiException {
      _settle('missed');
      return;
    }
    final other = r.obj('other') ?? const {};
    state = state.copyWith(
      orderId: r.str('orderId'),
      orderNumber: r.str('orderNumber'),
      otherRole: other.str('role', state.otherRole),
      otherName: other.str('name').isEmpty ? state.otherName : other.str('name'),
      phone: other.strN('phone'),
    );
    final join = r.obj('join');
    if (join == null) return _failed('no_token');
    await _connect(join);
    if (state.phase == CallPhase.connecting) {
      state = state.copyWith(phase: CallPhase.active, acceptedAt: DateTime.now());
      ref.read(nativeCallUiProvider)?.connected(id).ignore();
    }
  }

  Future<void> decline() async {
    final id = state.id;
    if (id == null) return;
    _settle(null);
    await _quiet(() => _api.post<Json>('/calls/$id/decline'));
  }

  Future<void> end() async {
    final id = state.id;
    if (id == null || !state.live) return;
    final wasRinging = state.phase == CallPhase.outgoing;
    _settle(wasRinging ? 'noAnswer' : 'ended');
    await _quiet(() => _api.post<Json>('/calls/$id/end'));
  }

  Future<void> _failed(String reason, {CallOutcome outcome = 'failed'}) async {
    final id = state.id;
    await _hangUp();
    state = state.copyWith(phase: CallPhase.ended, outcome: outcome);
    if (id != null) await _quiet(() => _api.post<Json>('/calls/$id/fail', {'reason': reason}));
  }

  /// "Use a phone call instead": the in-app call is over; open the dialer with the other person's number.
  Future<void> fallbackToPhone() async {
    final phone = state.phone;
    final id = state.id;
    if (state.live && id != null) {
      _settle(null);
      await _quiet(() => _api.post<Json>('/calls/$id/fail', {'reason': 'fallback'}));
    } else {
      dismiss();
    }
    if (phone != null) await ref.read(dialerProvider)(phone);
  }

  Future<void> toggleMute() async {
    final m = !state.muted;
    state = state.copyWith(muted: m);
    await _quiet(() async => _engine?.setMuted(m));
  }

  Future<void> toggleSpeaker() async {
    final on = !state.speaker;
    state = state.copyWith(speaker: on);
    await _quiet(() async => _engine?.setSpeaker(on));
  }

  /// Screenshots and widget tests stage a call without a server.
  @visibleForTesting
  void debugShow(CallState s) => state = s;

  void dismiss() {
    _dismissTimer?.cancel();
    state = const CallState();
  }

  /// Ends the call locally: drop the media, take down the native UI, show the outcome for a moment (failed calls
  /// stay until the person picks the phone call or closes).
  void _settle(CallOutcome? outcome) {
    _ringTimer?.cancel();
    final id = state.id;
    _hangUp().ignore();
    if (id != null) ref.read(nativeCallUiProvider)?.end(id).ignore();
    if (outcome == null) {
      state = const CallState();
      return;
    }
    state = state.copyWith(phase: CallPhase.ended, outcome: outcome);
    _dismissTimer?.cancel();
    _dismissTimer = Timer(const Duration(milliseconds: 1800), () {
      if (state.phase == CallPhase.ended && state.outcome != 'failed' && state.outcome != 'micDenied') state = const CallState();
    });
  }

  Future<void> _hangUp() async {
    final e = _engine;
    final sub = _engineSub;
    _engine = null;
    _engineSub = null;
    sub?.cancel().ignore();
    if (e != null) await _quiet(e.disconnect);
  }

  Future<void> _quiet(Future<void> Function() f) async {
    try {
      await f();
    } catch (_) {}
  }
}

final callControllerProvider = NotifierProvider<CallController, CallState>(CallController.new);
