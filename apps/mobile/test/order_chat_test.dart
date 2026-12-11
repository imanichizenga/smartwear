// M6 — the order's 3-party chat in the shopping app: role labels, trip events, a pin card, quick replies,
// "Share my location", live messages from the socket, read ticks from the rider, and the read-only state.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/core/location.dart';
import 'package:roj_flutter/core/realtime.dart';
import 'package:roj_flutter/ui/sw_image.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smartwear/app.dart';
import 'package:smartwear/router.dart';
import 'package:smartwear/state/providers.dart';

Json _fx(String name) => Map<String, dynamic>.from(jsonDecode(File('test/fixtures/$name.json').readAsStringSync()) as Map);

class _Api extends Api {
  _Api(TokenStore t, this.thread) : super(t, dio: Dio());
  final Json Function() thread;
  final posts = <(String, Object?)>[];

  @override
  Future<T> get<T>(String path, {Map<String, dynamic>? query}) async {
    final Object body = switch (path) {
      '/config/public' => _fx('config'),
      '/chat/threads/t-1/messages' => thread(),
      _ => <String, dynamic>{'items': <Object>[]},
    };
    return jsonDecode(jsonEncode(body)) as T;
  }

  @override
  Future<T> post<T>(String path, [Object? body, Map<String, String>? headers]) async {
    posts.add((path, body));
    final b = body is Map ? body : const {};
    final Object out = path == '/chat/threads/t-1/messages'
        ? {
            'id': 100 + posts.length,
            'clientId': b['clientId'],
            'sender': 'customer',
            'name': 'Neema',
            'body': b['body'] ?? '',
            'kind': b['location'] != null ? 'location' : 'text',
            'data': b['location'],
            'at': DateTime.now().toUtc().toIso8601String(),
          }
        : <String, dynamic>{};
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

class _SignedIn extends SessionNotifier {
  @override
  SessionState build() => SessionState(user: _fx('me').obj('user') ?? _fx('me'), ready: true);
  @override
  Future<void> restore() async {}
}

Future<(_Api, _Rt, ProviderContainer)> _open(WidgetTester t, {Json Function()? thread}) async {
  t.view.physicalSize = const Size(390 * 3, 844 * 3);
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
  SharedPreferences.setMockInitialValues({'sw.welcomed': true});
  final prefs = await SharedPreferences.getInstance();
  final api = _Api(TokenStore(), thread ?? () => _fx('chat_order'));
  final rt = _Rt(api);
  final container = ProviderContainer(overrides: [
    prefsProvider.overrideWithValue(prefs),
    apiProvider.overrideWithValue(api),
    realtimeProvider.overrideWithValue(rt),
    sessionProvider.overrideWith(_SignedIn.new),
  ]);
  addTearDown(container.dispose);
  await t.pumpWidget(UncontrolledProviderScope(container: container, child: const SmartWearApp()));
  container.read(routerProvider).go('/chat/t-1?title=Juma');
  for (var i = 0; i < 8; i++) {
    await t.pump(const Duration(milliseconds: 250));
  }
  return (api, rt, container);
}

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 6; i++) {
    await t.pump(const Duration(milliseconds: 250));
  }
}

void main() {
  swImageProvider = (_) => MemoryImage(base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMB/6X6N2cAAAAASUVORK5CYII='));

  testWidgets('three parties, events, pin, quick reply, share location, live message', (t) async {
    final (api, rt, _) = await _open(t);
    expect(find.text('Juma is delivering this order'), findsOneWidget);
    expect(find.text('Amina from Room Of Jeans joined'), findsOneWidget);
    expect(find.text('Blue gate, Mikocheni B'), findsOneWidget);
    expect(find.text(' · Rider'), findsWidgets);
    expect(find.text(' · Room Of Jeans'), findsWidgets);

    await t.tap(find.byKey(const ValueKey('quick-chat.quick.comingDown')));
    await _settle(t);
    final sent = api.posts.where((p) => p.$1 == '/chat/threads/t-1/messages').toList();
    expect((sent.last.$2 as Map)['body'], 'Coming down');

    await t.tap(find.byKey(const ValueKey('chat-share-location')));
    await _settle(t);
    final pin = api.posts.where((p) => p.$1 == '/chat/threads/t-1/messages').last.$2 as Map;
    expect((pin['location'] as Map)['lat'], LocationService.testFix.point.lat);

    // The rider writes: it appears live with the rider's label.
    rt.ev.add({
      'type': 'chat.message',
      'threadId': 't-1',
      'message': {'id': 900, 'sender': 'rider', 'name': 'Juma', 'kind': 'text', 'body': "I'm outside", 'at': DateTime.now().toUtc().toIso8601String()},
    });
    await _settle(t);
    expect(find.text("I'm outside"), findsOneWidget);

    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('read-only after the window: no composer, the closed line', (t) async {
    await _open(
      t,
      thread: () => {
        ..._fx('chat_order'),
        'thread': {...(_fx('chat_order')['thread'] as Map), 'canReply': false, 'window': {'open': false}},
      },
    );
    expect(find.text('This chat closed after the delivery. Use Help on the order to reach us.'), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-share-location')), findsNothing);
    expect(find.byType(TextField), findsNothing);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 1));
  });
}
