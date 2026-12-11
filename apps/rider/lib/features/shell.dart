import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:roj_flutter/l10n/strings.dart';
import 'package:roj_flutter/ui/kit.dart';
import 'package:roj_flutter/ui/tab_bar.dart';

import '../state/rider_state.dart';

/// Home · History · Delivered · Profile in the same floating, labelled bar as the shopping app. Home shows a gold
/// count of the deliveries assigned to the rider.
class RiderShell extends ConsumerWidget {
  const RiderShell({super.key, required this.shell});
  final StatefulNavigationShell shell;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final jobs = ref.watch(riderProvider.select((r) => r.value?.jobs.length ?? 0));
    return Scaffold(
      extendBody: true,
      body: shell,
      bottomNavigationBar: SwTabBar(
        currentIndex: shell.currentIndex,
        items: [
          SwTabItem(icon: Ic.house, label: s('rapp.tab.home'), badge: jobs),
          SwTabItem(icon: Ic.history, label: s('rapp.tab.history')),
          SwTabItem(icon: Ic.wallet, label: s('rapp.tab.delivered')),
          SwTabItem(icon: Ic.user, label: s('rapp.tab.profile')),
        ],
        onTap: (i) => shell.goBranch(i, initialLocation: i == shell.currentIndex),
      ),
    );
  }
}
