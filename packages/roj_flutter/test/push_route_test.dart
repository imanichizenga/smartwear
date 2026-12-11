// M8 — a tapped product push opens the product: the server sends `route: /p/<slug>`; older pushes carry ids.
import 'package:flutter_test/flutter_test.dart';
import 'package:roj_flutter/core/push.dart';

void main() {
  test('product push → product page; test pushes by slug; outside URLs are ignored', () {
    expect(PushService.routeOf({'type': 'campaign', 'campaignId': 'c-1', 'route': '/p/wide-leg-jeans'}), '/p/wide-leg-jeans');
    expect(PushService.routeOf({'type': 'campaign', 'productSlug': 'wide-leg-jeans', 'test': '1'}), '/p/wide-leg-jeans');
    expect(PushService.routeOf({'type': 'campaign', 'campaignId': 'c-2'}), '/campaign/c-2');
    expect(PushService.routeOf({'route': 'https://evil.example/p/x'}), isNull);
  });
}
