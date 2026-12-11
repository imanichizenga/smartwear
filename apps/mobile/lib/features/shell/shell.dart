
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:roj_flutter/core/api.dart';
import '../../state/providers.dart';
import 'package:roj_flutter/core/unread.dart';
import 'package:roj_flutter/l10n/strings.dart';
import 'package:roj_flutter/ui/kit.dart';
import 'package:roj_flutter/ui/tab_bar.dart';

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
      bottomNavigationBar: SwTabBar(
        currentIndex: shell.currentIndex,
        items: [
          for (var i = 0; i < tabs.length; i++)
            SwTabItem(
              icon: tabs[i].$1,
              label: tabs[i].$2,
              badge: i == 3 ? bagCount : 0,
              dot: i == 4 && unread > 0,
              dotLabel: i == 4 && unread > 0 ? s('notifications.unreadCount', {'count': '$unread'}) : null,
            ),
        ],
        onTap: (i) {
          ref.read(tabEventsProvider.notifier).tap(i, reselect: i == shell.currentIndex);
          shell.goBranch(i, initialLocation: i == shell.currentIndex);
        },
      ),
    );
  }
}

