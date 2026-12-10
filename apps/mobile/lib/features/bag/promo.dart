import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:roj_flutter/brand/a_loader.dart';
import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/core/money.dart';
import '../../state/providers.dart';
import 'package:roj_flutter/design/theme.dart';
import 'package:roj_flutter/l10n/strings.dart';
import 'package:roj_flutter/ui/kit.dart';

/// Where a shopper can type a promo code (`checkout.promoCodeEntry`): `hidden` (default — codes arrive by link),
/// `bag`, or `checkout` (a collapsed "Have a code?" in Checkout's summary).
String promoCodeEntry(WidgetRef ref) {
  final v = ref.watch(configProvider).value?.obj('checkout')?.str('promoCodeEntry', 'hidden') ?? 'hidden';
  return const ['hidden', 'bag', 'checkout'].contains(v) ? v : 'hidden';
}

/// The promo the cart carries, when the server accepted it.
Json? appliedPromo(Json cart) {
  final p = cart.obj('promo');
  return p != null && p['ok'] != false && p.str('code').isNotEmpty ? p : null;
}

/// Codes a promo link already applied this launch (the Bag route rebuilds; a link applies once).
final _linked = <String>{};

/// A promo link (`/bag?promo=CODE`, from a push, an SMS or a share) applies its code through the normal promo API,
/// then says "Code applied" — or the server's reason when the code can't be used.
Future<void> applyPromoLink(BuildContext context, WidgetRef ref, String raw) async {
  final code = raw.trim().toUpperCase();
  if (code.isEmpty || !_linked.add(code)) return;
  try {
    await ref.read(cartProvider.notifier).applyPromo(code);
    if (!context.mounted) return;
    final p = ref.read(cartProvider).value?.obj('promo');
    if (p != null && p['ok'] == false) {
      showSwToast(context, p.strN('message') ?? ref.s('common.error.body'), error: true);
    } else {
      showSwToast(context, ref.s('bag.promo.applied'), icon: Ic.tag);
    }
  } on ApiException catch (e) {
    _linked.remove(code);
    if (context.mounted) showSwToast(context, e.isNetwork ? ref.s('common.offlineAction') : e.message, error: true);
  }
}

/// Summary line for an applied promo: "Promo WELCOME10   −TZS 5,000  ×". The × removes it.
class PromoAppliedLine extends ConsumerStatefulWidget {
  const PromoAppliedLine({super.key, required this.promo, required this.discount, required this.currency, this.onChanged});
  final Json promo;
  final int discount;
  final String currency;
  final VoidCallback? onChanged;
  @override
  ConsumerState<PromoAppliedLine> createState() => _PromoAppliedLineState();
}

class _PromoAppliedLineState extends ConsumerState<PromoAppliedLine> {
  bool _busy = false;

  Future<void> _remove() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await ref.read(cartProvider.notifier).removePromo();
      widget.onChanged?.call();
    } on ApiException catch (e) {
      if (mounted) showSwToast(context, e.isNetwork ? ref.s('common.offlineAction') : e.message, error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    final s = ref.s;
    final code = widget.promo.str('code');
    return Padding(
      key: const ValueKey('promo-applied'),
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(children: [
        Icon(Ic.tag, size: 14, color: c.success),
        const SizedBox(width: SwSpace.s1),
        Expanded(child: Text(s('bag.promo.line', {'code': code}), style: context.type.bodyS.copyWith(color: c.muted), maxLines: 1, overflow: TextOverflow.ellipsis)),
        if (widget.discount > 0) Text('−${formatMoney(widget.discount, widget.currency)}', style: context.type.bodyS.copyWith(color: c.success)),
        Semantics(
          button: true,
          label: s('bag.promo.remove', {'code': code}),
          excludeSemantics: true,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _remove,
            child: SizedBox(width: 32, height: 28, child: Center(child: PendingSwap(pending: _busy, size: ALoaderSize.xs, child: Icon(Ic.x, size: 14, color: c.muted)))),
          ),
        ),
      ]),
    );
  }
}

/// The code box: field + Apply. Errors belong to the code that was tried; editing clears them.
class PromoCodeField extends ConsumerStatefulWidget {
  const PromoCodeField({super.key, this.onApplied, this.autofocus = false});
  final VoidCallback? onApplied;
  final bool autofocus;
  @override
  ConsumerState<PromoCodeField> createState() => _PromoCodeFieldState();
}

class _PromoCodeFieldState extends ConsumerState<PromoCodeField> {
  final _ctrl = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _apply() async {
    final code = _ctrl.text.trim();
    if (_busy || code.isEmpty) return;
    setState(() => _busy = true);
    try {
      await ref.read(cartProvider.notifier).applyPromo(code);
      final p = ref.read(cartProvider).value?.obj('promo');
      if (!mounted) return;
      if (p != null && p['ok'] == false) {
        setState(() => _error = p.strN('message') ?? ref.s('common.error.body'));
      } else {
        setState(() => _error = null);
        widget.onApplied?.call();
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.isNetwork ? ref.s('common.offlineAction') : e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.s;
    return Row(key: const ValueKey('promo-field'), crossAxisAlignment: CrossAxisAlignment.start, children: [
      Expanded(
        child: SwTextField(
          controller: _ctrl,
          hint: s('bag.promo'),
          leadingIcon: Ic.tag,
          error: _error,
          autofocus: widget.autofocus,
          textInputAction: TextInputAction.done,
          onChanged: (_) {
            if (_error != null) setState(() => _error = null);
          },
          onSubmitted: (_) => _apply(),
        ),
      ),
      const SizedBox(width: SwSpace.s2),
      SwButton(label: s('bag.promo.apply'), variant: SwButtonVariant.secondary, onPressed: _busy ? null : _apply),
    ]);
  }
}

/// Checkout mode: a quiet "Have a code?" text link that expands (150 ms) to the code box.
class CheckoutPromoEntry extends ConsumerStatefulWidget {
  const CheckoutPromoEntry({super.key, this.onApplied});
  final VoidCallback? onApplied;
  @override
  ConsumerState<CheckoutPromoEntry> createState() => _CheckoutPromoEntryState();
}

class _CheckoutPromoEntryState extends ConsumerState<CheckoutPromoEntry> {
  bool _open = false;
  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    return AnimatedSize(
      duration: context.reduceMotion ? Duration.zero : SwMotion.crossfade,
      curve: SwMotion.atelier,
      alignment: Alignment.topLeft,
      child: _open
          ? Padding(padding: const EdgeInsets.only(top: SwSpace.s2), child: PromoCodeField(autofocus: true, onApplied: widget.onApplied))
          : Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                key: const ValueKey('promo-have-code'),
                onPressed: () => setState(() => _open = true),
                style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: SwSpace.s2), minimumSize: const Size(0, 44), foregroundColor: c.ink),
                child: Text(ref.s('checkout.promo.have'), style: context.type.bodyS.copyWith(color: c.ink, decoration: TextDecoration.underline, decorationColor: c.hairline)),
              ),
            ),
    );
  }
}
