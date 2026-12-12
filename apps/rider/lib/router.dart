import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:roj_flutter/core/app_providers.dart';
import 'package:roj_flutter/ui/splash.dart';

import 'features/auth.dart';
import 'features/battery.dart';
import 'features/chat.dart';
import 'features/delivered.dart';
import 'features/history.dart';
import 'features/home.dart';
import 'features/navigation.dart';
import 'features/order.dart';
import 'features/profile.dart';
import 'features/shell.dart';
import 'state/app_state.dart';

final riderNavigatorKey = GlobalKey<NavigatorState>();

const _authPaths = ['/sign-in', '/sign-in/otp', '/sign-in/status'];

final riderRouterProvider = Provider<GoRouter>((ref) {
  final session = ValueNotifier(ref.read(sessionProvider));
  ref.listen(sessionProvider, (_, n) => session.value = n);
  ref.onDispose(session.dispose);
  final splashDone = ValueNotifier(ref.read(splashDoneProvider));
  ref.listen(splashDoneProvider, (_, n) => splashDone.value = n);
  ref.onDispose(splashDone.dispose);
  final update = ValueNotifier(ref.read(updateRequiredProvider));
  ref.listen(updateRequiredProvider, (_, n) => update.value = n);
  ref.onDispose(update.dispose);
  return GoRouter(
    navigatorKey: riderNavigatorKey,
    initialLocation: '/splash',
    refreshListenable: Listenable.merge([session, splashDone, update]),
    redirect: (context, state) {
      final s = session.value;
      final loc = state.matchedLocation;
      if (!s.ready) {
        if (loc == '/splash') return null;
        return '/splash?next=${Uri.encodeComponent(state.uri.toString())}';
      }
      if (loc == '/splash') {
        if (!splashDone.value) return null;
        final next = state.uri.queryParameters['next'];
        if (s.signedIn && next != null && next.startsWith('/') && !next.startsWith('/splash')) return next;
        return s.signedIn ? '/' : '/sign-in';
      }
      // An unsupported version shows only the update screen.
      if (update.value) return loc == '/update' ? null : '/update';
      if (loc == '/update') return '/';
      final completing = ref.read(sessionProvider.notifier).completingSignIn;
      if (s.signedIn && !completing && _authPaths.contains(loc)) return '/';
      if (!s.signedIn && !_authPaths.contains(loc)) return '/sign-in';
      return null;
    },
    routes: [
      GoRoute(path: '/splash', builder: (c, s) => const SplashScreen()),
      GoRoute(path: '/update', builder: (c, s) => const UpdateScreen()),
      GoRoute(
        path: '/sign-in',
        builder: (c, s) => RiderPhoneScreen(initialPhone: s.uri.queryParameters['phone']),
      ),
      GoRoute(
        path: '/sign-in/otp',
        builder: (c, s) => RiderOtpScreen(phone: s.uri.queryParameters['phone'] ?? ''),
      ),
      GoRoute(
        path: '/sign-in/status',
        builder: (c, s) =>
            GateScreen(code: s.uri.queryParameters['code'] ?? 'not_a_rider', reason: s.uri.queryParameters['reason'], phone: s.uri.queryParameters['phone']),
      ),
      GoRoute(path: '/disclosure', parentNavigatorKey: riderNavigatorKey, builder: (c, s) => const DisclosureScreen()),
      StatefulShellRoute.indexedStack(
        builder: (c, s, shell) => RiderShell(shell: shell),
        branches: [
          StatefulShellBranch(
            routes: [GoRoute(path: '/', builder: (c, s) => const HomeScreen())],
          ),
          StatefulShellBranch(
            routes: [GoRoute(path: '/history', builder: (c, s) => const HistoryScreen())],
          ),
          StatefulShellBranch(
            routes: [GoRoute(path: '/delivered', builder: (c, s) => const DeliveredScreen())],
          ),
          StatefulShellBranch(
            routes: [GoRoute(path: '/profile', builder: (c, s) => const ProfileScreen())],
          ),
        ],
      ),
      GoRoute(
        path: '/jobs/:id',
        parentNavigatorKey: riderNavigatorKey,
        builder: (c, s) => OrderScreen(jobId: s.pathParameters['id']!),
      ),
      GoRoute(path: '/battery', parentNavigatorKey: riderNavigatorKey, builder: (c, s) => const BatteryGuideScreen()),
      GoRoute(
        path: '/jobs/:id/navigate',
        parentNavigatorKey: riderNavigatorKey,
        builder: (c, s) => NavigationScreen(jobId: s.pathParameters['id']!),
      ),
      GoRoute(
        path: '/history/:id',
        parentNavigatorKey: riderNavigatorKey,
        builder: (c, s) => HistoryJobScreen(jobId: s.pathParameters['id']!),
      ),
      GoRoute(
        path: '/chat/:id',
        parentNavigatorKey: riderNavigatorKey,
        builder: (c, s) => RiderChatScreen(threadId: s.pathParameters['id']!, title: s.uri.queryParameters['title']),
      ),
    ],
  );
});
