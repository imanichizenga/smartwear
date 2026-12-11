import 'dart:async';
import 'dart:convert';

import 'package:sentry_flutter/sentry_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Error tracking for both apps (M10 §4), configured from Admin → Settings → Monitoring.
///
/// The DSN arrives in `GET /v1/config/public` (`monitoring.clientDsns.mobile|rider`). Sentry has to start before
/// `runApp` to catch start-up crashes, so it reads the copy of the config cached by the last launch: a DSN change
/// applies on the next app start. The release is the git SHA passed at build time (`--dart-define=GIT_SHA=…`).
///
/// Nothing personal leaves the phone: no screenshots, no view hierarchy, no request bodies or cookies, the user as
/// an id only, and phone numbers, tokens, exact coordinates and emails are redacted (same rules as the API's
/// apps/api/monitoring/sentry.py and @smartwear/shared/monitoring).
class ErrorTracking {
  ErrorTracking._();

  static const gitSha = String.fromEnvironment('GIT_SHA', defaultValue: 'dev');
  static const _configKey = 'sw.config';

  /// The DSN for [app] ('mobile' | 'rider') from a public config, or null when monitoring is off.
  static String? dsnFrom(Map<String, dynamic>? config, String app) {
    final m = config?['monitoring'];
    if (m is! Map || m['enabled'] != true) return null;
    final dsns = m['clientDsns'];
    final dsn = dsns is Map ? dsns[app] : null;
    if (dsn is! String || dsn.isEmpty) return null;
    final u = Uri.tryParse(dsn);
    return (u != null && u.hasScheme && u.userInfo.isNotEmpty && u.pathSegments.isNotEmpty) ? dsn : null;
  }

  /// Runs [appRunner] inside Sentry when the cached config has a DSN for [app]; otherwise runs it directly.
  static Future<void> run(SharedPreferences prefs, {required String app, required FutureOr<void> Function() appRunner}) async {
    Map<String, dynamic>? cfg;
    try {
      final raw = prefs.getString(_configKey);
      if (raw != null) cfg = Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      cfg = null;
    }
    final dsn = dsnFrom(cfg, app);
    if (dsn == null) {
      await appRunner();
      return;
    }
    final m = Map<String, dynamic>.from(cfg!['monitoring'] as Map);
    await SentryFlutter.init((o) {
      o.dsn = dsn;
      o.environment = (m['environment'] as String?)?.isNotEmpty == true ? m['environment'] as String : 'production';
      o.release = 'smartwear-$app@$gitSha';
      o.sampleRate = (m['errorSampleRate'] as num?)?.toDouble() ?? 1.0;
      o.tracesSampleRate = (m['tracesSampleRate'] as num?)?.toDouble() ?? 0.0;
      o.sendDefaultPii = false;
      o.attachScreenshot = false;
      o.attachViewHierarchy = false;
      o.beforeSend = (event, hint) => scrubEvent(event);
      o.beforeBreadcrumb = (crumb, hint) => crumb == null ? null : scrubBreadcrumb(crumb);
    }, appRunner: appRunner);
    Sentry.configureScope((s) => s.setTag('app', app));
  }

  /// Reports an error caught by our own handlers (no-op while Sentry is off).
  static Future<void> report(Object error, [StackTrace? stack]) async {
    if (Sentry.isEnabled) await Sentry.captureException(error, stackTrace: stack);
  }

  // ------------------------------------------------------------------ scrubbing

  static const _redact = '[scrubbed]';
  static const _sensitive = {
    'password', 'passwd', 'secret', 'token', 'authorization', 'cookie', 'session', 'sid', 'apikey', 'dsn', 'otp', 'pin', //
    'msisdn', 'phone', 'email', 'lat', 'latitude', 'lng', 'lon', 'longitude', 'location', 'destination', 'coords',
    'address', 'landmark', 'notes', 'note', 'national', 'licence', 'plate', 'payout', 'body', 'text', 'hash', 'key',
  };
  static const _safe = {'message', 'formatted', 'value', 'type', 'module', 'function', 'filename', 'abs_path', 'category', 'level', 'logger', 'context_line'};
  static final _split = RegExp(r'[_\-.\s]+|(?<=[a-z0-9])(?=[A-Z])');

  static bool isSensitiveKey(String k) {
    if (_safe.contains(k)) return false;
    if (k.toLowerCase().replaceAll(RegExp('[_-]'), '').contains('apikey')) return true;
    return k.split(_split).any((w) => w.isNotEmpty && _sensitive.contains(w.toLowerCase()));
  }

  static String scrubText(String s) => s
      .replaceAll(RegExp(r'eyJ[\w-]+\.[\w-]+\.[\w-]+'), _redact)
      .replaceAll(RegExp(r'(bearer|token)\s+[\w.\-~+/=]{12,}', caseSensitive: false), _redact)
      .replaceAll(RegExp(r'(?<!\d)(\+?255|0)\d{9}(?!\d)'), '[phone]')
      .replaceAll(RegExp(r'-?\d{1,3}\.\d{4,}\s*,\s*-?\d{1,3}\.\d{4,}'), '[location]')
      .replaceAll(RegExp(r'[\w.+-]+@[\w-]+\.[\w.-]+'), '[email]');

  static dynamic scrubValue(dynamic v, [int depth = 0]) {
    if (depth > 12) return v;
    if (v is String) return scrubText(v);
    if (v is List) return [for (final x in v) scrubValue(x, depth + 1)];
    if (v is Map) {
      return {
        for (final e in v.entries)
          e.key: (e.key is String && isSensitiveKey(e.key as String) && e.value is! Map && e.value is! List) ? _redact : scrubValue(e.value, depth + 1),
      };
    }
    return v;
  }

  static String scrubUrl(String url) {
    final i = url.indexOf('?');
    if (i < 0) return scrubText(url);
    final q = url.substring(i + 1).split('&').map((p) {
      final eq = p.indexOf('=');
      final k = eq < 0 ? p : p.substring(0, eq);
      if (isSensitiveKey(Uri.decodeQueryComponent(k))) return '$k=$_redact';
      return eq < 0 ? p : '$k=${scrubText(p.substring(eq + 1))}';
    });
    return '${scrubText(url.substring(0, i))}?${q.join('&')}';
  }

  static SentryEvent scrubEvent(SentryEvent e) {
    final r = e.request;
    if (r != null) {
      e.request = SentryRequest(
        url: r.url == null ? null : scrubUrl(r.url!),
        method: r.method,
        queryString: r.queryString == null ? null : scrubUrl('?${r.queryString}').substring(1),
        headers: {
          for (final h in r.headers.entries)
            h.key: const {'authorization', 'cookie', 'x-device-id', 'x-forwarded-for'}.contains(h.key.toLowerCase()) ? _redact : h.value,
        },
      );
    }
    final u = e.user;
    if (u != null) e.user = SentryUser(id: u.id);
    if (e.message != null) e.message!.formatted = scrubText(e.message!.formatted);
    for (final x in e.exceptions ?? const <SentryException>[]) {
      if (x.value != null) x.value = scrubText(x.value!);
    }
    // ignore: deprecated_member_use — still filled by some integrations, so it is scrubbed too
    if (e.extra != null) e.extra = Map<String, dynamic>.from(scrubValue(e.extra) as Map);
    if (e.tags != null) e.tags = {for (final t in e.tags!.entries) t.key: isSensitiveKey(t.key) ? _redact : scrubText(t.value)};
    e.breadcrumbs = e.breadcrumbs?.map(scrubBreadcrumb).toList();
    e.contexts.device?.name = null; // the phone's user-given name often holds the owner's name
    return e;
  }

  static Breadcrumb scrubBreadcrumb(Breadcrumb b) {
    if (b.message != null) b.message = scrubText(b.message!);
    if (b.data != null) {
      final d = Map<String, dynamic>.from(scrubValue(b.data) as Map);
      if (d['url'] is String) d['url'] = scrubUrl(d['url'] as String);
      b.data = d;
    }
    return b;
  }
}

/// Lets widget code report without importing Sentry.
void reportError(Object error, [StackTrace? stack]) => unawaited(ErrorTracking.report(error, stack));
