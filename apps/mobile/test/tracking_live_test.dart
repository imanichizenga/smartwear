// Customer tracking is live from the socket: no polling timer, and "updating…" appears only when the realtime
// socket has been down for more than 5 s (a snapshot is fetched then, every 15 s during the outage, and on
// reconnect).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smartwear/app.dart';
import 'package:roj_flutter/core/api.dart';
import 'package:smartwear/state/providers.dart';
import 'package:roj_flutter/core/realtime.dart';
import 'package:smartwear/router.dart';
import 'package:roj_flutter/ui/sw_image.dart';

Json _fx(String name) => Map<String, dynamic>.from(jsonDecode(File('test/fixtures/$name.json').readAsStringSync()) as Map);
final _order = _fx('track_on_the_way');
final _orderPath = '/me/orders/${_order['id']}';

class _Api extends Api {
  _Api(TokenStore t) : super(t, dio: Dio());
  int snapshots = 0;

  @override
  Future<T> get<T>(String path, {Map<String, dynamic>? query}) async {
    if (path == _orderPath) snapshots++;
    final Object body = switch (path) {
      '/config/public' => _fx('config'),
      _ when path == _orderPath => _order,
      _ => <String, dynamic>{'items': <Object>[]},
    };
    return jsonDecode(jsonEncode(body)) as T;
  }
}

/// A socket the test drives: connect/disconnect and push events.
class _FakeRealtime extends Realtime {
  _FakeRealtime(super.api);
  final conn = StreamController<bool>.broadcast();
  final ev = StreamController<RtEvent>.broadcast();
  bool up = true;
  final rooms = <String>[];

  @override
  Stream<bool> get connected => conn.stream;
  @override
  bool get isConnected => up;
  @override
  Stream<RtEvent> get events => ev.stream;
  @override
  void Function() subscribe(String room) {
    rooms.add(room);
    return () => rooms.remove(room);
  }

  void set(bool v) {
    up = v;
    conn.add(v);
  }
}

class _SignedIn extends SessionNotifier {
  @override
  SessionState build() => SessionState(user: _fx('me').obj('user') ?? _fx('me'), ready: true);
  @override
  Future<void> restore() async {}
}

Finder get _updating => find.textContaining('updating');

Future<void> _wait(WidgetTester t, Duration d) async {
  for (var left = d; left > Duration.zero; left -= const Duration(milliseconds: 500)) {
    await t.pump(const Duration(milliseconds: 500));
  }
}

void main() {
  swImageProvider = (_) => MemoryImage(base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMB/6X6N2cAAAAASUVORK5CYII='));

  testWidgets('no polling; "updating…" only after the socket is down for more than 5 s', (t) async {
    SharedPreferences.setMockInitialValues({'sw.welcomed': true});
    final prefs = await SharedPreferences.getInstance();
    final api = _Api(TokenStore());
    final rt = _FakeRealtime(api);
    final container = ProviderContainer(overrides: [
      prefsProvider.overrideWithValue(prefs),
      apiProvider.overrideWithValue(api),
      realtimeProvider.overrideWithValue(rt),
      sessionProvider.overrideWith(_SignedIn.new),
    ]);
    addTearDown(container.dispose);
    await t.pumpWidget(UncontrolledProviderScope(container: container, child: const SmartWearApp()));
    container.read(routerProvider).go('/orders/${_order['id']}/track');
    await _wait(t, const Duration(seconds: 2));

    expect(rt.rooms, contains('order.${_order['id']}'));
    expect(_updating, findsNothing);
    final first = api.snapshots;
    expect(first, greaterThanOrEqualTo(1));

    // Live for a minute with rider fixes: no snapshot fetches at all (the old screen polled every 10 s).
    for (var i = 0; i < 20; i++) {
      rt.ev.add({'type': 'rider.location', 'orderId': _order['id'], 'lat': -6.77 + i * 0.0002, 'lng': 39.23, 'heading': 80, 'etaSeconds': 300 - i * 3});
      await _wait(t, const Duration(seconds: 3));
    }
    expect(api.snapshots, first);
    expect(_updating, findsNothing);

    // A 4 s blip stays silent.
    rt.set(false);
    await _wait(t, const Duration(seconds: 4));
    expect(_updating, findsNothing);
    rt.set(true);
    await _wait(t, const Duration(seconds: 1));
    expect(api.snapshots, first + 1, reason: 'a reconnect refreshes the snapshot (events may have been missed)');

    // A real outage: the chip shows after 5 s, with a snapshot then and every 15 s while it lasts.
    rt.set(false);
    await _wait(t, const Duration(seconds: 4));
    expect(_updating, findsNothing);
    await _wait(t, const Duration(seconds: 2));
    expect(_updating, findsOneWidget);
    expect(api.snapshots, first + 2);
    await _wait(t, const Duration(seconds: 15));
    expect(api.snapshots, first + 3);

    // Back online: the chip goes away and the snapshot is refreshed once.
    rt.set(true);
    await _wait(t, const Duration(seconds: 1));
    expect(_updating, findsNothing);
    expect(api.snapshots, first + 4);
    await _wait(t, const Duration(seconds: 40));
    expect(api.snapshots, first + 4);

    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 1));
  });
}
