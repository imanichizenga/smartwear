import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:roj_flutter/core/api.dart';
import '../../state/providers.dart';
import 'package:roj_flutter/core/unread.dart';
import 'package:roj_flutter/design/theme.dart';
import 'package:roj_flutter/l10n/strings.dart';
import 'package:roj_flutter/ui/kit.dart';
import 'package:roj_flutter/ui/motion.dart';

/// Five tabs in a floating, frosted bar with thin icons. Tabs keep their state (indexed stack).
class AppShell extends ConsumerWidget {
  const AppShell({super.key, required this.shell});
  final StatefulNavigationShell shell;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final bagCount = ref.watch(cartProvider).value?.integer('itemCount') ?? 0;
    final unread = ref.watch(unreadCountProvider);
    final tabs = [
      (Ic.house, s('tab.home')),
      (Ic.compass, s('tab.discover')),
      (Ic.search, s('tab.search')),
      (Ic.shoppingBag, s('tab.bag')),
      (Ic.user, s('tab.profile')),
    ];
    return Scaffold(
      extendBody: true,
      body: shell,
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.only(bottom: SwSpace.s3),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: SwSpace.s5),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(SwRadius.full),
            child: BackdropFilter(
              filter: ui.ImageFilter.blur(sigmaX: 20, sigmaY: 20),
              child: Container(
                height: 64,
                decoration: BoxDecoration(
                  color: context.sw.surface.withValues(alpha: 0.82),
                  borderRadius: BorderRadius.circular(SwRadius.full),
                  border: Border.all(color: context.sw.hairline),
                ),
                child: LayoutBuilder(builder: (context, box) {
                  final w = box.maxWidth / tabs.length;
                  return Stack(children: [
                    // The pill glides to the selected tab (spring-like ease, no bounce).
                    AnimatedPositioned(
                      duration: context.reduceMotion ? Duration.zero : const Duration(milliseconds: 420),
                      curve: SwMotion.atelier,
                      left: w * shell.currentIndex + (w - 52) / 2,
                      top: 8,
                      width: 52,
                      height: 48,
                      child: DecoratedBox(decoration: BoxDecoration(color: context.sw.ink.withValues(alpha: 0.06), borderRadius: BorderRadius.circular(SwRadius.full))),
                    ),
                    Row(children: [
                      for (var i = 0; i < tabs.length; i++)
                        Expanded(
                          child: _Tab(
                            icon: tabs[i].$1,
                            label: tabs[i].$2,
                            selected: i == shell.currentIndex,
                            badge: i == 3 ? bagCount : 0,
                            dot: i == 4 && unread > 0,
                            dotLabel: i == 4 && unread > 0 ? s('notifications.unreadCount', {'count': '$unread'}) : null,
                            onTap: () {
                              HapticFeedback.selectionClick();
                              ref.read(tabEventsProvider.notifier).tap(i, reselect: i == shell.currentIndex);
                              shell.goBranch(i, initialLocation: i == shell.currentIndex);
                            },
                          ),
                        ),
                    ]),
                  ]);
                }),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Tab extends StatelessWidget {
  const _Tab({required this.icon, required this.label, required this.selected, required this.onTap, this.badge = 0, this.dot = false, this.dotLabel});
  final IconData icon;
  final String label;
  final bool selected;
  final int badge;

  /// A 6 dp accent dot (unread notifications on Profile), scaling in and out like the badge.
  final bool dot;
  final String? dotLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final fg = context.sw.ink;
    final dim = context.sw.muted;
    return Semantics(
      selected: selected,
      button: true,
      label: [badge > 0 ? '$label, $badge items' : label, ?dotLabel].join(', '),
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          Stack(clipBehavior: Clip.none, children: [
            AnimatedScale(
              scale: selected ? 1.08 : 1,
              duration: context.reduceMotion ? Duration.zero : SwMotion.base,
              curve: SwMotion.atelier,
              child: TweenAnimationBuilder<Color?>(
                tween: ColorTween(end: selected ? fg : dim),
                duration: SwMotion.base,
                builder: (_, col, _) => Icon(icon, size: 22, color: col),
              ),
            ),
            Positioned(
              right: -8,
              top: -4,
              child: AnimatedScale(
                scale: badge > 0 ? 1 : 0,
                duration: context.reduceMotion ? Duration.zero : SwMotion.base,
                curve: Curves.easeOutBack,
                child: Bump(
                  value: badge,
                  scale: 0.35,
                  child: Container(
                    constraints: const BoxConstraints(minWidth: 16),
                    height: 16,
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(color: context.sw.accent, borderRadius: BorderRadius.circular(8)),
                    child: RollingText('${badge > 0 ? badge : ''}', style: context.type.caption.copyWith(fontSize: 10, height: 1, color: context.sw.onAccent, fontWeight: FontWeight.w700)),
                  ),
                ),
              ),
            ),
            Positioned(
              right: -3,
              top: -1,
              child: AnimatedScale(
                key: const ValueKey('tab-dot'),
                scale: dot ? 1 : 0,
                duration: context.reduceMotion ? Duration.zero : SwMotion.base,
                curve: Curves.easeOutBack,
                child: Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(color: context.sw.accent, shape: BoxShape.circle),
                ),
              ),
            ),
          ]),
          const SizedBox(height: 3),
          // Every tab is labelled (same words as the web tab bar); large text is capped so the bar keeps its height.
          MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.15,
            child: AnimatedDefaultTextStyle(
              duration: context.reduceMotion ? Duration.zero : SwMotion.base,
              curve: SwMotion.atelier,
              style: context.type.caption.copyWith(fontSize: 10.5, height: 1.2, letterSpacing: 0.1, color: selected ? fg : dim, fontWeight: selected ? FontWeight.w700 : FontWeight.w500),
              child: Text(label, maxLines: 1, overflow: TextOverflow.fade, softWrap: false),
            ),
          ),
        ]),
      ),
    );
  }
}
