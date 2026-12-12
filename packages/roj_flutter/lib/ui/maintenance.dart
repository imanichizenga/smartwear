import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/api.dart';
import '../core/app_providers.dart';
import '../design/theme.dart';
import '../l10n/strings.dart';
import 'kit.dart';

/// Maintenance message for the current language: the admin's Swahili text when set, else their English text,
/// else our own calm default. Shared by the gate and its tests.
String maintenanceMessage(Json features, String locale, S s) {
  final sw = locale == 'sw' ? features.str('maintenanceMessageSw') : '';
  final en = features.str('maintenanceMessage');
  return sw.isNotEmpty ? sw : (en.isNotEmpty ? en : s('maintenance.body'));
}

/// M10 §6 — a calm "We'll be right back" screen over the shopping app while Admin → Feature flags → Maintenance
/// mode is on. It appears from the public config, or immediately when any request comes back 503 `maintenance`;
/// it checks again every minute and on "Try again". Tracking an order, chat and support stay reachable
/// ([allow]): the server keeps them working during maintenance too.
class MaintenanceGate extends ConsumerStatefulWidget {
  const MaintenanceGate({super.key, required this.child, required this.currentPath, this.routeChanges, this.onOpenOrders, this.allow = const ['/splash', '/orders', '/chat', '/support', '/privacy']});
  final Widget child;
  final String Function() currentPath;
  /// Rebuilds on navigation (the router delegate), so the allowed routes open up as the shopper moves.
  final Listenable? routeChanges;
  final VoidCallback? onOpenOrders;
  final List<String> allow;

  @override
  ConsumerState<MaintenanceGate> createState() => _MaintenanceGateState();
}

class _MaintenanceGateState extends ConsumerState<MaintenanceGate> {
  String? _forced; // message from a 503 before the config caught up
  Timer? _poll;
  late final Api _api;

  @override
  void initState() {
    super.initState();
    _api = ref.read(apiProvider);
    _api.onMaintenance = (msg) {
      if (!mounted) return;
      setState(() => _forced = msg);
      _retry(clearForced: false);
    };
  }

  @override
  void dispose() {
    _poll?.cancel();
    _api.onMaintenance = null;
    super.dispose();
  }

  /// Reads the config straight from the server (not the cached copy) and shares it with the whole app.
  Future<void> _retry({bool clearForced = true}) async {
    try {
      final c = await _api.get<Json>('/config/public');
      if (!mounted) return;
      ref.read(configProvider.notifier).replace(c);
      if (clearForced) setState(() => _forced = null);
    } catch (_) {
      // Still unreachable: stay on the calm screen; the next minute tries again.
    }
  }

  @override
  Widget build(BuildContext context) {
    final cfg = ref.watch(configProvider).value ?? const <String, dynamic>{};
    final features = cfg.obj('features') ?? const <String, dynamic>{};
    final on = features.flag('maintenanceMode') || _forced != null;
    // While it's on, look again every minute so the shop reopens by itself.
    if (on && _poll == null) {
      _poll = Timer.periodic(const Duration(seconds: 60), (_) => _retry());
    } else if (!on && _poll != null) {
      _poll!.cancel();
      _poll = null;
    }
    if (widget.routeChanges != null && on) {
      return ListenableBuilder(listenable: widget.routeChanges!, builder: (context, _) => _layout(context, features, on));
    }
    return _layout(context, features, on);
  }

  Widget _layout(BuildContext context, Json features, bool on) {
    final path = widget.currentPath();
    final show = on && !widget.allow.any(path.startsWith);
    final locale = ref.watch(localeProvider);
    final s = S(locale);
    final text = features.flag('maintenanceMode') ? maintenanceMessage(features, locale, s) : (_forced?.isNotEmpty == true ? _forced! : s('maintenance.body'));
    final signedIn = ref.watch(sessionProvider).signedIn;
    return Stack(fit: StackFit.expand, children: [
      widget.child,
      if (show)
        Positioned.fill(
          key: const ValueKey('maintenance-gate'),
          child: Material(
            color: context.sw.canvas,
            child: SafeArea(
              child: Center(
                child: SingleChildScrollView(
                  child: EmptyState(
                    icon: Ic.clock,
                    title: s('maintenance.title'),
                    body: text,
                    action: Column(mainAxisSize: MainAxisSize.min, children: [
                      SwButton(key: const ValueKey('maintenance-retry'), label: s('maintenance.retry'), icon: Ic.rotateCcw, onPressed: _retry),
                      if (signedIn && widget.onOpenOrders != null) ...[
                        const SizedBox(height: SwSpace.s3),
                        SwButton(key: const ValueKey('maintenance-orders'), label: s('maintenance.orders'), icon: Ic.package, variant: SwButtonVariant.ghost, onPressed: widget.onOpenOrders),
                      ],
                    ]),
                  ),
                ),
              ),
            ),
          ),
        ),
    ]);
  }
}
