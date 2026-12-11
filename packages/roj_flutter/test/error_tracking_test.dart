import 'package:flutter_test/flutter_test.dart';
import 'package:roj_flutter/core/error_tracking.dart';
import 'package:sentry_flutter/sentry_flutter.dart';

void main() {
  test('DSN only when monitoring is on and the DSN is valid', () {
    final cfg = {
      'monitoring': {'enabled': true, 'clientDsns': {'rider': 'https://pub@o1.ingest.sentry.io/9', 'mobile': 'nonsense'}},
    };
    expect(ErrorTracking.dsnFrom(cfg, 'rider'), 'https://pub@o1.ingest.sentry.io/9');
    expect(ErrorTracking.dsnFrom(cfg, 'mobile'), isNull);
    expect(ErrorTracking.dsnFrom({'monitoring': {...cfg['monitoring']!, 'enabled': false}}, 'rider'), isNull);
    expect(ErrorTracking.dsnFrom(null, 'rider'), isNull);
  });

  test('key names follow the API rules', () {
    for (final k in ['pin', 'accessToken', 'api_key', 'contactPhone', 'lat', 'location_details']) {
      expect(ErrorTracking.isSensitiveKey(k), isTrue, reason: k);
    }
    for (final k in ['shipping', 'message', 'status', 'order_number']) {
      expect(ErrorTracking.isSensitiveKey(k), isFalse, reason: k);
    }
  });

  test('events lose personal data', () {
    final e = SentryEvent(
      message: SentryMessage('rider 0712345678 stuck at -6.771234, 39.240112'),
      user: SentryUser(id: 'u1', email: 'a@b.co', ipAddress: '1.2.3.4', name: 'Asha'),
      request: SentryRequest(url: 'https://api/v1/jobs?token=abc&page=2', method: 'GET', headers: {'Authorization': 'Bearer x', 'Accept': 'json'}, data: {'phone': '1'}),
      exceptions: [SentryException(type: 'StateError', value: 'call +255712345678 failed')],
      breadcrumbs: [Breadcrumb(message: 'GET /v1/me', data: {'url': 'https://api/v1/x?phone=0712345678', 'status_code': 200, 'destination': {'lat': -6.7, 'lng': 39.2}})],
    );
    final s = ErrorTracking.scrubEvent(e);
    expect(s.message!.formatted, 'rider [phone] stuck at [location]');
    expect(s.user!.toJson(), {'id': 'u1'});
    expect(s.request!.url, 'https://api/v1/jobs?token=[scrubbed]&page=2');
    expect(s.request!.headers, {'Authorization': '[scrubbed]', 'Accept': 'json'});
    expect(s.request!.data, isNull);
    expect(s.exceptions!.single.value, 'call [phone] failed');
    final d = s.breadcrumbs!.single.data!;
    expect(d['url'], 'https://api/v1/x?phone=[scrubbed]');
    expect(d['status_code'], 200);
    expect(d['destination'], {'lat': '[scrubbed]', 'lng': '[scrubbed]'});
  });
}
