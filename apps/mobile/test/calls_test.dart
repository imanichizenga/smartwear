// M7 — in-app calls in the shopping app: an incoming call from the rider (accept → live timer → end), the
// "Call in app / Phone call" choice, the dialer when calls are disabled, and "Use a phone call instead" when the
// in-app call can't connect. The media engine and the dialer are fakes; signalling comes from a fake socket.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/core/calls.dart';
import 'package:roj_flutter/core/realtime.dart';
import 'package:roj_flutter/ui/call.dart';
import 'package:roj_flutter/ui/sw_image.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smartwear/app.dart';
import 'package:smartwear/state/providers.dart';

Json _fx(String name) => Map<String, dynamic>.from(jsonDecode(File('test/fixtures/$name.json').readAsStringSync()) as Map);

class _Api extends Api {
  _Api(TokenStore t, {required this.provider}) : super(t, dio: Dio());
  final String provider;
  final posts = <(String, Object?)>[];

  @override
  Future<T> get<T>(String path, {Map<String, dynamic>? query}) async {
    final Object body = switch (path) {
      '/config/public' => {..._fx('config'), 'calls': {'provider': provider, 'ringTimeoutSeconds': 30}},
      _ => <String, dynamic>{'items': <Object>[]},
    };
    return jsonDecode(jsonEncode(body)) as T;
  }

  @override
  Future<T> post<T>(String path, [Object? body, Map<String, String>? headers]) async {
    posts.add((path, body));
    final b = body is Map ? body : const {};
    final other = {'role': 'rider', 'name': 'Juma', 'phone': '+255712000111'};
    final join = {'provider': 'livekit', 'url': 'wss://calls.test', 'room': 'call-1', 'token': 'jwt', 'identity': 'customer-1'};
    final Object out = switch (path) {
      '/calls' when b['mode'] == 'native' => {'id': 'c-n', 'mode': 'native', 'status': 'native', 'orderNumber': 'RJ-1042', 'other': other, 'tel': '+255712000111'},
      '/calls' => {'id': 'c-out', 'mode': 'in_app', 'status': 'ringing', 'orderId': 'o-1', 'orderNumber': 'RJ-1042', 'other': other, 'tel': '+255712000111', 'join': join},
      '/calls/c-in/accept' => {'id': 'c-in', 'mode': 'in_app', 'status': 'accepted', 'orderId': 'o-1', 'orderNumber': 'RJ-1042', 'other': other, 'join': join},
      _ => <String, dynamic>{},
    };
    return jsonDecode(jsonEncode(out)) as T;
  }
}

class _Rt extends Realtime {
  _Rt(super.api);
  final ev = StreamController<RtEvent>.broadcast();
  @override
  Stream<bool> get connected => const Stream.empty();
  @override
  bool get isConnected => true;
  @override
  Stream<RtEvent> get events => ev.stream;
  @override
  void Function() subscribe(String room) => () {};
  @override
  bool emit(Map<String, dynamic> event) => true;
}

class _Engine implements CallEngine {
  _Engine({this.fail = false});
  final bool fail;
  final calls = <String>[];
  final _ev = StreamController<String>.broadcast();
  @override
  Stream<String> get events => _ev.stream;
  @override
  Future<void> connect(String url, String token) async {
    calls.add('connect $url');
    if (fail) throw Exception('ICE failed');
  }

  @override
  Future<void> setMuted(bool muted) async => calls.add('muted $muted');
  @override
  Future<void> setSpeaker(bool on) async => calls.add('speaker $on');
  @override
  Future<void> disconnect() async => calls.add('disconnect');
}

class _SignedIn extends SessionNotifier {
  @override
  SessionState build() => SessionState(user: _fx('me').obj('user') ?? _fx('me'), ready: true);
  @override
  Future<void> restore() async {}
}

typedef _World = ({_Api api, _Rt rt, _Engine engine, List<String> dialed, ProviderContainer container});

Future<_World> _open(WidgetTester t, {String provider = 'livekit', bool failConnect = false}) async {
  t.view.physicalSize = const Size(390 * 3, 844 * 3);
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
  SharedPreferences.setMockInitialValues({'sw.welcomed': true});
  final prefs = await SharedPreferences.getInstance();
  final api = _Api(TokenStore(), provider: provider);
  final rt = _Rt(api);
  final engine = _Engine(fail: failConnect);
  final dialed = <String>[];
  final container = ProviderContainer(overrides: [
    prefsProvider.overrideWithValue(prefs),
    apiProvider.overrideWithValue(api),
    realtimeProvider.overrideWithValue(rt),
    sessionProvider.overrideWith(_SignedIn.new),
    callEngineFactoryProvider.overrideWithValue(() => engine),
    dialerProvider.overrideWithValue((p) async => dialed.add(p)),
  ]);
  addTearDown(container.dispose);
  await t.pumpWidget(UncontrolledProviderScope(container: container, child: const SmartWearApp()));
  await _settle(t);
  return (api: api, rt: rt, engine: engine, dialed: dialed, container: container);
}

Future<void> _settle(WidgetTester t, [int n = 8]) async {
  for (var i = 0; i < n; i++) {
    await t.pump(const Duration(milliseconds: 250));
  }
}

String _status(WidgetTester t) => t.widget<Text>(find.byKey(const ValueKey('call-status'))).data ?? '';

void main() {
  swImageProvider = (_) => MemoryImage(base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMB/6X6N2cAAAAASUVORK5CYII='));

  testWidgets('incoming call from the rider: ring, accept, live timer, mute, end', (t) async {
    final w = await _open(t);
    w.rt.ev.add({'type': 'call.ringing', 'callId': 'c-in', 'orderId': 'o-1', 'orderNumber': 'RJ-1042', 'to': 'customer', 'from': {'role': 'rider', 'name': 'Juma'}});
    await _settle(t, 3);
    expect(find.byKey(const ValueKey('call-screen')), findsOneWidget);
    expect(find.byKey(const ValueKey('call-role-rider')), findsOneWidget);
    expect(find.text('Juma'), findsOneWidget);
    expect(find.text('Order RJ-1042'), findsOneWidget);
    expect(_status(t), 'Incoming call');

    await t.tap(find.byKey(const ValueKey('call-accept')));
    await _settle(t, 3);
    expect(w.api.posts.map((p) => p.$1), contains('/calls/c-in/accept'));
    expect(w.engine.calls, contains('connect wss://calls.test'));
    expect(_status(t), matches(RegExp(r'^00:0\d$')));

    await t.tap(find.byKey(const ValueKey('call-mute')));
    await _settle(t, 2);
    expect(w.engine.calls, contains('muted true'));
    expect(find.text('Unmute'), findsOneWidget);

    await t.tap(find.byKey(const ValueKey('call-end')));
    await _settle(t, 2);
    expect(w.api.posts.map((p) => p.$1), contains('/calls/c-in/end'));
    expect(w.engine.calls, contains('disconnect'));
    expect(_status(t), 'Call ended');
    await _settle(t, 10);
    expect(find.byKey(const ValueKey('call-screen')), findsNothing);
  });

  testWidgets('outgoing in-app call rings, the rider declines', (t) async {
    final w = await _open(t);
    await w.container.read(callControllerProvider.notifier).start(orderId: 'o-1', to: 'rider', name: 'Juma');
    await _settle(t, 2);
    expect(w.api.posts.first.$1, '/calls');
    expect(w.api.posts.first.$2, {'orderId': 'o-1', 'to': 'rider', 'mode': 'in_app'});
    expect(_status(t), 'Calling…');
    w.rt.ev.add({'type': 'call.ringing', 'callId': 'c-out', 'to': 'rider', 'from': {'role': 'customer'}});
    await _settle(t, 1);
    expect(_status(t), 'Ringing…');
    w.rt.ev.add({'type': 'call.declined', 'callId': 'c-out'});
    await _settle(t, 1);
    expect(_status(t), 'Call declined');
    expect(w.engine.calls, contains('disconnect'));
    await _settle(t, 10);
  });

  testWidgets('a call that cannot connect offers the phone call', (t) async {
    final w = await _open(t, failConnect: true);
    await w.container.read(callControllerProvider.notifier).start(orderId: 'o-1', to: 'rider', name: 'Juma');
    await _settle(t, 2);
    expect(_status(t), "Couldn't connect the call");
    expect(w.api.posts.map((p) => p.$1), contains('/calls/c-out/fail'));
    await t.tap(find.byKey(const ValueKey('call-fallback')));
    await _settle(t, 3);
    expect(w.dialed, ['+255712000111']);
    expect(find.byKey(const ValueKey('call-screen')), findsNothing);
  });

  // CallHost's element is a WidgetRef (ConsumerWidget); the sheet needs a context under the Navigator.
  WidgetRef refOf(WidgetTester t) => t.element(find.byType(CallHost)) as WidgetRef;
  BuildContext pageOf(WidgetTester t) => t.state<NavigatorState>(find.byType(Navigator).first).context;

  testWidgets('with calls disabled the call button goes straight to the dialer (logged)', (t) async {
    final w = await _open(t, provider: 'disabled');
    unawaited(showCallOptions(pageOf(t), refOf(t), orderId: 'o-1', to: 'rider', name: 'Juma', phone: '+255712000111'));
    await _settle(t, 3);
    expect(find.text('Call Juma'), findsNothing);
    expect(w.api.posts.single.$1, '/calls');
    expect(w.api.posts.single.$2, {'orderId': 'o-1', 'to': 'rider', 'mode': 'native'});
    expect(w.dialed, ['+255712000111']);
    expect(find.byKey(const ValueKey('call-screen')), findsNothing);
  });

  testWidgets('the call choice sheet: in app or phone call', (t) async {
    final w = await _open(t);
    unawaited(showCallOptions(pageOf(t), refOf(t), orderId: 'o-1', to: 'rider', name: 'Juma', phone: '+255712000111'));
    await _settle(t, 3);
    expect(find.text('Call Juma'), findsOneWidget);
    expect(find.byKey(const ValueKey('call-option-app')), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('call-option-phone')));
    await _settle(t, 3);
    expect(w.api.posts.single.$1, '/calls');
    expect(w.api.posts.single.$2, {'orderId': 'o-1', 'to': 'rider', 'mode': 'native'});
    expect(w.dialed, ['+255712000111']);
  });
}
