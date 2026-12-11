import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderOrFamily;
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'push.dart';

/* ------------------------------------------------------------------ device prefs */

/// SharedPreferences is opened once in main() and injected (tests inject an in-memory instance).
final prefsProvider = Provider<SharedPreferences>((ref) => throw UnimplementedError('prefsProvider must be overridden in main()'));

final themeModeProvider = NotifierProvider<ThemeModeNotifier, ThemeMode>(ThemeModeNotifier.new);

class ThemeModeNotifier extends Notifier<ThemeMode> {
  @override
  ThemeMode build() => switch (ref.read(prefsProvider).getString('sw.theme')) { 'light' => ThemeMode.light, 'dark' => ThemeMode.dark, _ => ThemeMode.system };
  void set(ThemeMode m) {
    state = m;
    ref.read(prefsProvider).setString('sw.theme', m.name);
  }
}

/// Can we reach the API? Drives the global offline banner. Starts optimistic.
final onlineProvider = NotifierProvider<OnlineNotifier, bool>(OnlineNotifier.new);

class OnlineNotifier extends Notifier<bool> {
  @override
  bool build() => true;
  void set(bool v) {
    if (state != v) state = v;
  }
}

/* ------------------------------------------------------------------ public runtime config */

/// `GET /v1/config/public` — feature flags, branding, currency, checkout options, map style, min version.
/// Served from the last cached copy instantly, refreshed in the background.
final configProvider = AsyncNotifierProvider<ConfigNotifier, Json>(ConfigNotifier.new);

class ConfigNotifier extends AsyncNotifier<Json> {
  static const _key = 'sw.config';
  @override
  Future<Json> build() async {
    final prefs = ref.read(prefsProvider);
    final cached = prefs.getString(_key);
    final fresh = ref.read(apiProvider).get<Json>('/config/public').then((c) {
      prefs.setString(_key, jsonEncode(c));
      return c;
    });
    if (cached != null) {
      fresh.then((c) => state = AsyncData(c), onError: (_) {});
      try {
        return Map<String, dynamic>.from(jsonDecode(cached) as Map);
      } catch (_) {
        // Corrupt cache: fall through to the network copy.
      }
    }
    try {
      return await fresh;
    } catch (_) {
      // First launch offline / API down: run on safe defaults (every reader treats missing keys as
      // defaults) and keep trying in the background — never leave the app stuck on the splash.
      _retry = Timer(Duration(seconds: math.min(60, 5 << _attempt)), () {
        _attempt = math.min(_attempt + 1, 4);
        ref.invalidateSelf();
      });
      ref.onDispose(() => _retry?.cancel());
      return const <String, dynamic>{};
    }
  }

  Timer? _retry;
  int _attempt = 0;

  /// A fresher copy fetched elsewhere (e.g. checkout re-reads the location mode).
  void replace(Json c) {
    state = AsyncData(c);
    ref.read(prefsProvider).setString(_key, jsonEncode(c));
  }
}

extension ConfigX on Json {
  bool feature(String k) => obj('features')?[k] != false;
  String get currency => obj('localization')?.str('currency', 'TZS') ?? 'TZS';
}

/* ------------------------------------------------------------------ session */

/// SharedPreferences as a [KeyValueStore] — the token store mirrors the (non-secret) device id here.
class PrefsKv implements KeyValueStore {
  PrefsKv(this.prefs);
  final SharedPreferences prefs;
  @override
  Future<String?> read(String key) async => prefs.getString(key);
  @override
  Future<void> write(String key, String value) => prefs.setString(key, value);
  @override
  Future<void> delete(String key) => prefs.remove(key);
}

class SessionState {
  const SessionState({this.user, this.ready = false, bool? signedIn, this.endedBy}) : _signedIn = signedIn;
  final Json? user;
  final bool ready;
  final bool? _signedIn;

  /// Set when the server ended the session (admin block / revoke), so the UI can say why.
  final SignOutReason? endedBy;
  bool get signedIn => _signedIn ?? user != null;
  bool get isRider => user?['isRider'] == true || user?.obj('rider') != null;
}

final sessionProvider = NotifierProvider<SessionNotifier, SessionState>(SessionNotifier.new);

/// Sign-in persists until the user signs out or the server definitively ends the session. Restore never waits
/// for the network: a stored refresh token means "signed in" straight away (with the cached user), and `/me`
/// is revalidated in the background. Offline, timeouts and 5xx never sign anyone out.
/// Providers holding one account's data (the customer app's cart and wishlist) register here so they reload when
/// someone signs in or out. Registration happens when the provider is defined (`final p = sessionScoped(...)`).
final List<ProviderOrFamily> _sessionScoped = [];

T sessionScoped<T extends ProviderOrFamily>(T provider) {
  _sessionScoped.add(provider);
  return provider;
}

class SessionNotifier extends Notifier<SessionState> {
  @override
  SessionState build() {
    final api = ref.read(apiProvider);
    api.onSignedOut = _ended;
    api.onRefreshed = (u) {
      if (state.signedIn) state = SessionState(user: u, ready: true);
    };
    return const SessionState();
  }

  Api get _api => ref.read(apiProvider);
  TokenStore get _tokens => ref.read(tokenStoreProvider);

  /// True from a successful sign-in until the auth screen has navigated on (quiz, Home or back to where the
  /// shopper started). The router's "signed-in users can't see auth screens" guard waits for it, so it can't
  /// race the screen's own navigation.
  bool completingSignIn = false;
  void finishSignIn() => completingSignIn = false;

  Future<void> restore() async {
    final tokens = _tokens;
    if (!tokens.loaded) await tokens.load();
    if (!tokens.signedIn) {
      state = const SessionState(ready: true);
      return;
    }
    state = SessionState(user: tokens.cachedUser, signedIn: true, ready: true);
    unawaited(revalidate());
  }

  /// Leave the splash with whatever we know (used when restoring takes too long or fails).
  void markReady() {
    if (state.ready) return;
    final t = _tokens;
    state = SessionState(user: t.cachedUser, signedIn: t.signedIn, ready: true);
  }

  /// Refresh the user from `/me`. Errors keep the current session; a real revocation arrives through
  /// [Api.onSignedOut] (the 401 → refresh → definitive failure path).
  Future<void> revalidate() async {
    if (!_tokens.signedIn) return;
    try {
      final me = await _api.get<Json>('/me');
      if (_tokens.signedIn) await _setUser(me.obj('user') ?? me);
    } on ApiException {
      // offline / server trouble: stay signed in with what we have
    }
  }

  Future<void> _setUser(Json user) async {
    await _tokens.saveUser(user);
    state = SessionState(user: user, ready: true);
  }

  /// Set just before an action that ends the session on purpose (deleting the account), so the resulting
  /// revocation signs out quietly instead of saying "you were signed out".
  bool _expectingSignOut = false;
  void expectSignOut() => _expectingSignOut = true;
  void cancelExpectedSignOut() => _expectingSignOut = false;

  void _ended(SignOutReason reason) {
    if (!state.signedIn) return;
    state = SessionState(ready: true, endedBy: _expectingSignOut ? null : reason);
    _expectingSignOut = false;
    _resetSessionScoped();
  }

  /// Returns the API's `isNewUser` so the caller can offer the (skippable) style quiz.
  Future<bool> completeLogin(Json payload) async {
    final tokens = _tokens;
    await tokens.save(payload.str('accessToken'), payload.str('refreshToken'), sessionId: payload.strN('sessionId'));
    final user = payload.obj('user');
    if (user != null) await tokens.saveUser(user);
    state = SessionState(user: user, signedIn: true, ready: true);
    _resetSessionScoped();
    return payload.flag('isNewUser');
  }

  Future<void> requestOtp(String phone) => _api.post<Json>('/auth/otp/request', {'phone': phone});

  Future<bool> verifyOtp(String phone, String code) async {
    final device = await _tokens.ensureDeviceId();
    final app = ref.read(appKindProvider);
    final r = await _api.post<Json>('/auth/otp/verify', {'phone': phone, 'code': code, 'deviceId': device, 'platform': _platform, 'appVersion': appVersion, if (app != 'customer') 'app': app, 'acceptLegal': true});
    completingSignIn = true;
    return completeLogin(r);
  }

  Future<bool> google(String idToken) async {
    final device = await _tokens.ensureDeviceId();
    // The sign-in screens say "By continuing you agree to the Terms and Privacy Policy": recorded with the session.
    final r = await _api.post<Json>('/auth/google', {'idToken': idToken, 'deviceId': device, 'platform': _platform, 'appVersion': appVersion, 'acceptLegal': true});
    completingSignIn = true;
    return completeLogin(r);
  }

  Future<void> signOut() async {
    // While still authenticated: stop this account's pushes reaching this phone.
    await ref.read(pushServiceProvider).unregister();
    try {
      await _api.post<Json>('/auth/logout');
    } on ApiException {
      // Signing out locally must always work, even offline.
    }
    await _tokens.clear();
    state = const SessionState(ready: true);
    _resetSessionScoped();
  }

  /// After the account was deleted (the server already ended every session): forget it locally, quietly.
  Future<void> forgetLocally() async {
    _expectingSignOut = false;
    await _tokens.clear();
    state = const SessionState(ready: true);
    _resetSessionScoped();
  }

  void updateUser(Json user) {
    state = SessionState(user: user, ready: true);
    unawaited(_tokens.saveUser(user));
  }

  void _resetSessionScoped() {
    for (final p in _sessionScoped) {
      ref.invalidate(p);
    }
  }

  static String get _platform => defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android';
}
