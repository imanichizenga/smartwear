import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/core/app_providers.dart';
import 'package:roj_flutter/design/theme.dart';
import 'package:roj_flutter/l10n/strings.dart';
import 'package:roj_flutter/ui/kit.dart';
import 'package:roj_flutter/ui/legal.dart';
import 'package:roj_flutter/ui/rows.dart';

import '../state/app_state.dart';
import '../state/rider_state.dart';
import 'auth.dart' show callSupport;

/// Profile: photo, vehicle, documents (with expiry warnings), payout method, language, theme, the assignment sound,
/// support, version, sign out. Same rows as the shopping app's Profile.
class ProfileScreen extends ConsumerWidget {
  const ProfileScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final c = context.sw;
    final st = ref.watch(riderProvider).value;
    final r = st?.rider ?? const <String, dynamic>{};
    final docs = ref.watch(documentsProvider).value?.list('items') ?? const <Json>[];
    final v = r.obj('vehicle');
    final payout = r.obj('payout');
    return Scaffold(
      body: ListView(
        padding: EdgeInsets.fromLTRB(SwSpace.s5, context.safe.top + SwSpace.s6, SwSpace.s5, 120 + context.safe.bottom),
        children: [
          Row(
            children: [
              Avatar(user: {'name': r.str('name'), 'avatar': r['photo']}, size: 80, border: 0),
              const SizedBox(width: SwSpace.s4),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(r.str('name'), style: context.type.displayS, maxLines: 2, overflow: TextOverflow.ellipsis),
                    Text(r.str('phone'), style: context.type.bodyS.copyWith(color: c.muted)),
                    if (r.obj('homeStore') != null) Text(r.obj('homeStore')!.str('name'), style: context.type.caption.copyWith(color: c.subtle)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: SwSpace.s6),
          Reveal(
            index: 1,
            child: RowGroup(
              children: [
                ProfileRow(
                  icon: Ic.bike,
                  label: s('rapp.profile.vehicle'),
                  subtitle: v == null
                      ? null
                      : [
                          s('rapp.vehicle.${v.str('type')}'),
                          v.strN('make'),
                          v.strN('color'),
                          v.strN('plate'),
                        ].whereType<String>().where((x) => x.isNotEmpty).join(' · '),
                  chevron: false,
                ),
                ProfileRow(
                  icon: Ic.wallet,
                  label: s('rapp.profile.payout'),
                  subtitle: payout == null
                      ? s('rapp.payout.none')
                      : [
                          s('rapp.payout.${payout.str('method')}'),
                          payout.strN('provider') ?? payout.strN('bank'),
                          payout.strN('account'),
                        ].whereType<String>().join(' · '),
                  chevron: false,
                ),
              ],
            ),
          ),
          SectionHeader(
            s('rapp.profile.documents'),
            padding: const EdgeInsets.only(top: SwSpace.s6, bottom: SwSpace.s3),
          ),
          Reveal(
            index: 2,
            child: docs.isEmpty
                ? Text(s('rapp.doc.none'), style: context.type.bodyS.copyWith(color: c.muted))
                : RowGroup(children: [for (final d in docs) _DocRow(doc: d)]),
          ),
          const SizedBox(height: SwSpace.s6),
          Reveal(
            index: 3,
            child: RowGroup(
              children: [
                ProfileRow(
                  icon: Ic.globe,
                  label: s('rapp.profile.language'),
                  trailing: Text(ref.watch(localeProvider) == 'sw' ? 'Kiswahili' : 'English', style: context.type.bodyS.copyWith(color: c.muted)),
                  onTap: () => _language(context, ref),
                ),
                ProfileRow(
                  icon: Ic.sunMoon,
                  label: s('rapp.profile.theme'),
                  trailing: Text(s('rapp.profile.theme.${ref.watch(themeModeProvider).name}'), style: context.type.bodyS.copyWith(color: c.muted)),
                  onTap: () => _theme(context, ref),
                ),
                ProfileRow(
                  icon: Ic.volume2,
                  label: s('rapp.profile.sound'),
                  chevron: false,
                  onTap: () async {
                    await ref.read(assignmentAlertProvider).play(force: true);
                    if (context.mounted) showSwToast(context, s('rapp.profile.soundPlayed'), icon: Ic.bell);
                  },
                ),
                ProfileRow(key: const ValueKey('profile-battery'), icon: Ic.zap, label: s('rapp.battery.title'), onTap: () => context.push('/battery')),
                ProfileRow(icon: Ic.messageCircle, label: s('rapp.profile.support'), onTap: () => callSupport(context, ref)),
              ],
            ),
          ),
          SectionHeader(s('legal.title'), padding: const EdgeInsets.only(top: SwSpace.s6, bottom: SwSpace.s3)),
          const Reveal(index: 4, child: LegalRows(slugs: ['rider-terms', 'privacy'])),
          const SizedBox(height: SwSpace.s6),
          RowGroup(
            children: [
              ProfileRow(icon: Ic.logOut, label: s('rapp.profile.signOut'), chevron: false, onTap: () => _signOut(context, ref)),
              // M10 §2: the store-required in-app deletion. Becomes an offboarding request (paid first, then erased).
              ProfileRow(icon: Ic.trash2, label: s('rapp.profile.delete'), danger: true, chevron: false, onTap: () => _delete(context, ref)),
            ],
          ),
          Padding(
            padding: const EdgeInsets.all(SwSpace.s8),
            child: Center(
              child: Text(s('rapp.profile.version', {'version': appVersion}), style: context.type.caption.copyWith(color: c.subtle)),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _signOut(BuildContext context, WidgetRef ref) async {
    final s = ref.s;
    if (await confirmSw(context, title: s('rapp.profile.signOut'), body: s('rapp.profile.signOutConfirm'), confirm: s('rapp.profile.signOut')) &&
        context.mounted) {
      final st = ref.read(riderProvider).value;
      if (st != null && st.online) await ref.read(riderProvider.notifier).setOnline(false).catchError((_) => null);
      await ref.read(sessionProvider.notifier).signOut();
    }
  }

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final s = ref.s;
    if (!await confirmSw(context, title: s('rapp.delete.title'), body: s('rapp.delete.body'), confirm: s('rapp.delete.confirm'), danger: true) || !context.mounted) return;
    try {
      await ref.read(apiProvider).delete<Json>('/me');
    } on ApiException catch (e) {
      if (context.mounted) showSwToast(context, e.message, icon: Ic.circleAlert);
      return;
    }
    if (context.mounted) showSwToast(context, s('rapp.delete.done'), icon: Ic.check);
    await ref.read(sessionProvider.notifier).forgetLocally();
  }

  void _language(BuildContext context, WidgetRef ref) {
    _choices(
      context,
      ref,
      title: ref.s('rapp.profile.language'),
      options: const [('en', 'English'), ('sw', 'Kiswahili')],
      selected: ref.read(localeProvider),
      onSelect: (v) {
        ref.read(localeProvider.notifier).set(v);
        ref.read(apiProvider).patch<Json>('/me', {'locale': v}).ignore();
      },
    );
  }

  void _theme(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    _choices(
      context,
      ref,
      title: s('rapp.profile.theme'),
      options: [('system', s('rapp.profile.theme.system')), ('light', s('rapp.profile.theme.light')), ('dark', s('rapp.profile.theme.dark'))],
      selected: ref.read(themeModeProvider).name,
      onSelect: (v) => ref.read(themeModeProvider.notifier).set(ThemeMode.values.byName(v)),
    );
  }

  void _choices(
    BuildContext context,
    WidgetRef ref, {
    required String title,
    required List<(String, String)> options,
    required String selected,
    required ValueChanged<String> onSelect,
  }) {
    showSwSheet<void>(
      context,
      title: title,
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(SwSpace.s5, 0, SwSpace.s5, SwSpace.s6 + ctx.safe.bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (k, label) in options)
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  onSelect(k);
                  Navigator.pop(ctx);
                },
                child: SizedBox(
                  height: 52,
                  child: Row(
                    children: [
                      Expanded(child: Text(label, style: ctx.type.bodyM)),
                      if (k == selected) Icon(Ic.check, size: 18, color: ctx.sw.ink),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _DocRow extends ConsumerWidget {
  const _DocRow({required this.doc});
  final Json doc;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    final c = context.sw;
    final exp = DateTime.tryParse(doc.str('expiresAt'));
    final now = DateTime.now();
    final date = exp == null ? null : '${exp.day}/${exp.month}/${exp.year}';
    final (String? sub, Widget? trailing) = switch (exp) {
      null => (null, null),
      _ when exp.isBefore(now) => (s('rapp.doc.expired', {'date': date}), Icon(Ic.circleAlert, size: 18, color: c.danger)),
      _ when exp.difference(now).inDays <= 30 => (s('rapp.doc.expiresSoon', {'date': date}), Icon(Ic.circleAlert, size: 18, color: c.warning)),
      _ => (s('rapp.doc.expires', {'date': date}), null),
    };
    return ProfileRow(
      icon: doc.flag('verified') ? Ic.shield : Ic.receipt,
      label: s('rapp.doc.${doc.str('kind', 'other')}'),
      subtitle: [?sub, if (doc.strN('number') != null) '•••${doc.str('number')}'].join(' · '),
      trailing: trailing,
      chevron: false,
    );
  }
}
