import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:roj_flutter/ui/call.dart';
import 'package:roj_flutter/brand/brand.dart';
import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/core/app_providers.dart';
import 'package:roj_flutter/core/push.dart';
import 'package:roj_flutter/core/session_keeper.dart';
import 'package:roj_flutter/design/theme.dart';
import 'package:roj_flutter/l10n/strings.dart';
import 'package:roj_flutter/ui/kit.dart';
import 'package:roj_flutter/ui/legal.dart';
import 'package:roj_flutter/ui/offline_banner.dart';

import 'features/battery.dart' show LocationLostBanner;
import 'router.dart';
import 'state/app_state.dart';

/// Room Of Jeans Rider: the same design system, theme, fonts, brand and loader as the shopping app.
class RiderApp extends ConsumerWidget {
  const RiderApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(riderRouterProvider);
    final locale = ref.watch(localeProvider);
    final brand = ref.watch(brandProvider);
    S.brand = brand.name;
    ref.watch(sessionKeeperProvider);
    ref.watch(riderPushRouterProvider);
    ref.watch(appStateReporterProvider);
    ref.listen<SessionState>(sessionProvider, (prev, next) {
      if (prev?.signedIn != true || next.signedIn || next.endedBy == null) return;
      router.go('/sign-in');
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final ctx = riderNavigatorKey.currentContext;
        if (ctx == null || !ctx.mounted) return;
        final s = S(ref.read(localeProvider));
        showSwToast(ctx, s(next.endedBy == SignOutReason.blocked ? 'auth.signedOut.blocked' : 'auth.signedOut.revoked'), error: true);
      });
    });
    return MaterialApp.router(
      title: S(locale)('rapp.name'),
      debugShowCheckedModeBanner: false,
      routerConfig: router,
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      themeMode: ref.watch(themeModeProvider),
      locale: Locale(locale),
      supportedLocales: const [Locale('en'), Locale('sw')],
      localizationsDelegates: const [GlobalMaterialLocalizations.delegate, GlobalWidgetsLocalizations.delegate, GlobalCupertinoLocalizations.delegate],
      builder: (context, child) {
        final mq = MediaQuery.of(context);
        return MediaQuery(
          data: mq.copyWith(textScaler: mq.textScaler.clamp(maxScaleFactor: 1.3)),
          child: BrandScope(
            brand: brand,
            child: SkeletonScope(
              // M10 §2: new Rider terms / Privacy Policy versions are asked on a tab screen, never mid-job.
              child: LegalUpdateGate(
                navigatorContext: () => riderNavigatorKey.currentContext,
                canShow: () => const {'/', '/history', '/delivered', '/profile'}.contains(router.routerDelegate.currentConfiguration.uri.path),
                child: Stack(fit: StackFit.expand, children: [child!, const LocationLostBanner(), const OfflineBanner(), const CallHost()]),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// A tapped notification opens its delivery (`jobId` → `/jobs/:id`) or chat (`threadId` → `/chat/:id`).
String? riderRouteOf(Map<String, dynamic> data) {
  final r = data['route']?.toString();
  if (r != null && r.startsWith('/jobs/')) return r;
  if (data['threadId'] != null) return '/chat/${data['threadId']}';
  if (data['jobId'] != null) return '/jobs/${data['jobId']}';
  return null;
}

final riderPushRouterProvider = Provider<void>((ref) {
  final push = ref.read(pushServiceProvider);
  final router = ref.read(riderRouterProvider);
  Future<void> go(Map<String, dynamic> data) async {
    final route = riderRouteOf(data);
    if (route == null) return;
    for (var i = 0; i < 60 && (!ref.read(sessionProvider).ready || router.routerDelegate.currentConfiguration.uri.path == '/splash'); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    if (ref.read(sessionProvider).signedIn) router.push(route);
  }

  final sub = push.opens.listen((d) {
    push.takePendingOpen();
    go(d);
  });
  ref.onDispose(sub.cancel);
  WidgetsBinding.instance.addPostFrameCallback((_) async {
    await push.init();
    final pending = push.takePendingOpen();
    if (pending != null) await go(pending);
  });
});
