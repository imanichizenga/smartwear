import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/design/theme.dart';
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
    final fresh = ref.watch(riderProvider.select((r) {
      final state = r.value;
      if (state == null) return null;
      return state.jobs.where((j) => state.fresh.contains(j.str('id'))).firstOrNull;
    }));
    return Scaffold(
      extendBody: true,
      body: Column(children: [
        if (fresh != null)
          Material(
            color: context.sw.accent,
            child: SafeArea(
              bottom: false,
              child: Semantics(
                liveRegion: true,
                button: true,
                child: InkWell(
                  key: const ValueKey('new-delivery'),
                  onTap: () {
                    final id = fresh.str('id');
                    ref.read(riderProvider.notifier).markSeen(id);
                    context.push('/jobs/$id');
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                    child: Row(children: [
                      Icon(Ic.shoppingBag, color: context.sw.onAccent),
                      const SizedBox(width: 12),
                      Expanded(child: Text("${s('rapp.newAssignment')} · ${fresh.str('orderNumber')}",
                        style: context.type.titleS.copyWith(color: context.sw.onAccent))),
                      Icon(Ic.chevronRight, color: context.sw.onAccent),
                    ]),
                  ),
                ),
              ),
            ),
          ),
        Expanded(child: shell),
      ]),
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
