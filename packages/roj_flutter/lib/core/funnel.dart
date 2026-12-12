import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'api.dart';
import 'app_providers.dart';

/// M10 §6 — privacy-respecting funnel counters. Sends only the event name and "app": no account, device or
/// position, and no auth header. Off when Admin → Settings → Launch → Shopping funnel is off. Never throws.
/// Events: product_view, checkout_opened, categories_menu_opened, tracking_opened (the server counts the rest).
void trackFunnel(WidgetRef ref, String name) {
  try {
    final launch = ref.read(configProvider).value?.obj('launch');
    if (launch != null && launch['funnelAnalytics'] == false) return;
    ref.read(apiProvider).dio.post<dynamic>('/analytics/events', data: {
      'events': [
        {'name': name, 'platform': 'app'},
      ],
    }, options: Options(extra: const {'noAuth': true})).ignore();
  } catch (_) {
    // Analytics never gets in the way.
  }
}
