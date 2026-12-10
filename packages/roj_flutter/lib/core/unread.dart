import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'api.dart';
import 'app_providers.dart';
import 'realtime.dart';

/// Unread notifications, for the Profile tab dot and the Notifications row badge (the Home bell is gone).
/// Fetched on start and on resume (`GET /notifications/unread-count`), kept current by the realtime socket
/// (`notification` / `notifications.unread` on the user's room). 0 while signed out.
final unreadCountProvider = NotifierProvider<UnreadCountNotifier, int>(UnreadCountNotifier.new);

class UnreadCountNotifier extends Notifier<int> {
  @override
  int build() {
    final signedIn = ref.watch(sessionProvider.select((s) => s.signedIn));
    if (!signedIn) return 0;
    final sub = ref.read(realtimeProvider).events.listen(_onEvent);
    final life = AppLifecycleListener(onResume: refresh);
    ref.onDispose(() {
      sub.cancel();
      life.dispose();
    });
    unawaited(Future.microtask(refresh));
    return 0;
  }

  Future<void> refresh() async {
    if (!ref.read(sessionProvider).signedIn) return;
    try {
      final r = await ref.read(apiProvider).get<Json>('/notifications/unread-count');
      state = r.integer('unread');
    } catch (_) {
      // Offline or older API: keep what we have.
    }
  }

  /// The inbox knows the exact number after it loads or marks something read.
  void set(int unread) => state = unread < 0 ? 0 : unread;

  void _onEvent(RtEvent e) {
    final type = e['type'];
    if (type != 'notifications.unread' && type != 'notification') return;
    final n = e['unread'];
    if (n is num) {
      state = n.toInt();
    } else if (type == 'notification') {
      state = state + 1;
    }
  }
}
