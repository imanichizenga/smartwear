import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/core/money.dart';
import 'package:roj_flutter/design/theme.dart';
import 'package:roj_flutter/l10n/strings.dart';
import 'package:roj_flutter/ui/kit.dart';

/// Status chip for a job ("Assigned", "To the store", … "Delivered").
class JobStatusChip extends ConsumerWidget {
  const JobStatusChip(this.status, {super.key});
  final String status;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tone = switch (status) {
      'ACCEPTED' => ChipTone.accent,
      'COMPLETED' => ChipTone.success,
      'CANCELLED' || 'RELEASED' => ChipTone.neutral,
      'ARRIVED' => ChipTone.warning,
      _ => ChipTone.ink,
    };
    return SwChip(ref.s('rapp.status.$status'), tone: tone);
  }
}

/// "Paid" (success) or "Collect TZS 85,000" (warning) — what the rider has to do about money at the door.
class PaymentBadge extends ConsumerWidget {
  const PaymentBadge({super.key, required this.job});
  final Json job;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final collect = job.obj('payment')?.integer('collect') ?? 0;
    if (collect <= 0) return SwChip(ref.s('rapp.paid'), tone: ChipTone.success, icon: Ic.check);
    return SwChip(ref.s('rapp.collect', {'amount': formatMoney(collect, job.str('currency', 'TZS'))}), tone: ChipTone.warning, icon: Ic.banknote);
  }
}

/// A coloured place dot: gold = store, black = customer (the same colours as the map pins).
class PlaceDot extends StatelessWidget {
  const PlaceDot({super.key, required this.store});
  final bool store;
  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    return Container(
      width: 10,
      height: 10,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: store ? c.mapOffice : c.mapClient,
        border: Border.all(color: c.mapRing, width: 1.5),
        boxShadow: [BoxShadow(color: c.ink.withValues(alpha: 0.15), blurRadius: 3)],
      ),
    );
  }
}

/// Up to three item photos, then "+N".
class ItemThumbs extends StatelessWidget {
  const ItemThumbs({super.key, required this.items, this.size = 40});
  final List<Json> items;
  final double size;
  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    final shown = items.take(3).toList();
    final more = items.length - shown.length;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final i in shown)
          Padding(
            padding: const EdgeInsets.only(right: SwSpace.s1),
            child: SizedBox.square(
              dimension: size,
              child: i.obj('image') != null
                  ? SwImage(i.obj('image'), aspectRatio: 1, radius: SwRadius.xs)
                  : DecoratedBox(
                      decoration: BoxDecoration(color: c.ink.withValues(alpha: 0.05), borderRadius: BorderRadius.circular(SwRadius.xs)),
                      child: Icon(Ic.shirt, size: size * 0.45, color: c.subtle),
                    ),
            ),
          ),
        if (more > 0)
          Container(
            width: size,
            height: size,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: c.ink.withValues(alpha: 0.06), borderRadius: BorderRadius.circular(SwRadius.xs)),
            child: Text('+$more', style: context.type.caption.copyWith(fontWeight: FontWeight.w700)),
          ),
      ],
    );
  }
}

/// One number of a stats strip: value over an uppercase label.
class StatCell extends StatelessWidget {
  const StatCell({super.key, required this.label, required this.value, this.icon});
  final String label;
  final Widget value;
  final IconData? icon;
  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    return Expanded(
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (icon != null) ...[Icon(icon, size: 14, color: c.accent), const SizedBox(width: 3)],
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: DefaultTextStyle.merge(style: context.type.priceM, child: value),
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            caps(label),
            style: context.type.labelS.copyWith(color: c.muted),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}

/// "Today", "Yesterday" or "Mon 8 Dec".
String dayLabel(S s, DateTime d) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(d.year, d.month, d.day);
  final diff = today.difference(day).inDays;
  if (diff == 0) return s('rapp.today');
  if (diff == 1) return s('rapp.history.yesterday');
  const en = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  const sw = ['Jtatu', 'Jnne', 'Jtano', 'Alh', 'Ijumaa', 'Jmosi', 'Jpili'];
  const mEn = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  final wd = (s.locale == 'sw' ? sw : en)[d.weekday - 1];
  return '$wd ${d.day} ${mEn[d.month - 1]}';
}

String hhmm(DateTime d) => '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
