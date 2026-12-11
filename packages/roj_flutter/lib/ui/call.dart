import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../brand/roomofjeans.g.dart';
import '../core/api.dart';
import '../core/app_providers.dart';
import '../core/calls.dart';
import '../design/theme.dart';
import '../l10n/strings.dart';
import 'icons.dart';
import 'kit.dart';
import 'order_chat.dart';
import 'pressable.dart';
import 'rows.dart';

/// Milestone 7 — the in-app call screen, drawn above every screen while a call is live (put [CallHost] in the
/// app's `builder` stack): avatar with gold pulse rings while ringing, name, role badge, order number, timer,
/// mute / speaker / end, Accept / Decline for an incoming call, and "Use a phone call instead" when the in-app
/// call can't connect.
class CallHost extends ConsumerWidget {
  const CallHost({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final st = ref.watch(callControllerProvider);
    final show = st.phase != CallPhase.idle;
    return IgnorePointer(
      ignoring: !show,
      child: AnimatedSwitcher(
        duration: context.reduceMotion ? Duration.zero : SwMotion.base,
        switchInCurve: Curves.easeOutCubic,
        transitionBuilder: (child, a) => FadeTransition(
          opacity: a,
          child: SlideTransition(position: Tween(begin: const Offset(0, 0.04), end: Offset.zero).animate(a), child: child),
        ),
        child: show ? CallScreen(key: const ValueKey('call-screen'), state: st) : const SizedBox.shrink(),
      ),
    );
  }
}

ChatRole _role(String r) => switch (r) {
  'customer' => ChatRole.customer,
  'rider' => ChatRole.rider,
  _ => ChatRole.staff,
};

class CallScreen extends ConsumerWidget {
  const CallScreen({super.key, required this.state});
  final CallState state;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.sw;
    final s = ref.s;
    final ctl = ref.read(callControllerProvider.notifier);
    final role = _role(state.otherRole);
    final ringing = state.phase == CallPhase.outgoing || state.phase == CallPhase.incoming;
    final failed = state.phase == CallPhase.ended && (state.outcome == 'failed' || state.outcome == 'micDenied');
    final name = state.otherName.isEmpty ? chatRoleName(context, role) : state.otherName;
    return Material(
      color: c.canvas,
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: Theme.of(context).brightness == Brightness.dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s4, SwSpace.s5, SwSpace.s6),
            child: Column(children: [
              if (state.orderNumber.isNotEmpty)
                Container(
                  key: const ValueKey('call-order'),
                  padding: const EdgeInsets.symmetric(horizontal: SwSpace.s3, vertical: 6),
                  decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(SwRadius.full), border: Border.all(color: c.hairline)),
                  child: Text(s('call.about', {'number': state.orderNumber}), style: context.type.caption.copyWith(color: c.muted, fontFeatures: const [FontFeature.tabularFigures()])),
                ),
              const Spacer(flex: 2),
              PulseRings(active: ringing, size: 220, child: _CallAvatar(role: role, name: name)),
              const SizedBox(height: SwSpace.s5),
              Text(name, key: const ValueKey('call-name'), style: context.type.displayS, textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis),
              const SizedBox(height: SwSpace.s2),
              _RoleBadge(role: role),
              const SizedBox(height: SwSpace.s4),
              _Status(state: state),
              const Spacer(flex: 3),
              if (state.phase == CallPhase.incoming)
                Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                  _RoundAction(key: const ValueKey('call-decline'), icon: Ic.phoneOff, label: s('call.decline'), bg: c.danger, fg: Colors.white, onTap: ctl.decline),
                  _RoundAction(key: const ValueKey('call-accept'), icon: Ic.phone, label: s('call.accept'), bg: c.success, fg: Colors.white, onTap: ctl.accept),
                ])
              else if (failed) ...[
                if (state.phone != null)
                  SwButton(key: const ValueKey('call-fallback'), label: s('call.fallback'), icon: Ic.phone, expand: true, large: true, onPressed: ctl.fallbackToPhone),
                const SizedBox(height: SwSpace.s3),
                SwButton(key: const ValueKey('call-close'), label: s('call.close'), variant: SwButtonVariant.secondary, expand: true, onPressed: ctl.dismiss),
              ] else if (state.phase != CallPhase.ended) ...[
                Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                  _RoundAction(key: const ValueKey('call-mute'), icon: state.muted ? Ic.micOff : Ic.mic, label: s(state.muted ? 'call.unmute' : 'call.mute'), bg: state.muted ? c.ink : c.surface, fg: state.muted ? c.onInk : c.ink, border: !state.muted, selected: state.muted, onTap: ctl.toggleMute),
                  _RoundAction(key: const ValueKey('call-end'), icon: Ic.phoneOff, label: s('call.end'), bg: c.danger, fg: Colors.white, onTap: ctl.end),
                  _RoundAction(key: const ValueKey('call-speaker'), icon: state.speaker ? Ic.volume2 : Ic.volumeX, label: s('call.speaker'), bg: state.speaker ? c.ink : c.surface, fg: state.speaker ? c.onInk : c.ink, border: !state.speaker, selected: state.speaker, onTap: ctl.toggleSpeaker),
                ]),
                if (state.phone != null) ...[
                  const SizedBox(height: SwSpace.s5),
                  PressableLink(
                    key: const ValueKey('call-phone'),
                    onTap: ctl.fallbackToPhone,
                    semanticLabel: s('call.fallback'),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: SwSpace.s3, vertical: SwSpace.s2),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(Ic.smartphone, size: 16, color: c.muted),
                        const SizedBox(width: 6),
                        Text(s('call.phone'), style: context.type.label.copyWith(color: c.muted, decoration: TextDecoration.underline, decorationColor: c.hairline)),
                      ]),
                    ),
                  ),
                ],
              ] else
                const SizedBox(height: 120),
            ]),
          ),
        ),
      ),
    );
  }
}

class _CallAvatar extends StatelessWidget {
  const _CallAvatar({required this.role, required this.name});
  final ChatRole role;
  final String name;
  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    if (role == ChatRole.staff) {
      return Container(
        width: 112,
        height: 112,
        decoration: BoxDecoration(shape: BoxShape.circle, color: c.ink, border: Border.all(color: c.accent, width: 2)),
        alignment: Alignment.center,
        child: Image.asset(RojAssets.mark, width: 52, height: 52, cacheWidth: 156, color: c.accent),
      );
    }
    return Avatar(user: {'name': name}, size: 112, border: 0);
  }
}

class _RoleBadge extends StatelessWidget {
  const _RoleBadge({required this.role});
  final ChatRole role;
  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    final color = chatRoleColor(context, role);
    return Container(
      key: ValueKey('call-role-${role.name}'),
      padding: const EdgeInsets.symmetric(horizontal: SwSpace.s3, vertical: 4),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(SwRadius.full), border: Border.all(color: color.withValues(alpha: 0.35))),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (role == ChatRole.staff) ...[Image.asset(RojAssets.mark, width: 12, height: 12, cacheWidth: 36), const SizedBox(width: 4)],
        Text(chatRoleName(context, role), style: context.type.labelS.copyWith(color: role == ChatRole.customer ? c.ink : color, fontWeight: FontWeight.w600)),
      ]),
    );
  }
}

class _Status extends ConsumerStatefulWidget {
  const _Status({required this.state});
  final CallState state;
  @override
  ConsumerState<_Status> createState() => _StatusState();
}

class _StatusState extends ConsumerState<_Status> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && widget.state.phase == CallPhase.active) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.s;
    final c = context.sw;
    final st = widget.state;
    String text;
    var color = c.muted;
    switch (st.phase) {
      case CallPhase.outgoing:
        text = s(st.ringing ? 'call.ringing' : 'call.calling');
      case CallPhase.incoming:
        text = s('call.incoming');
      case CallPhase.connecting:
        text = s('call.connecting');
      case CallPhase.active:
        final d = st.acceptedAt == null ? Duration.zero : DateTime.now().difference(st.acceptedAt!);
        text = '${d.inMinutes.toString().padLeft(2, '0')}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';
        color = c.ink;
      case CallPhase.ended:
        text = s(switch (st.outcome) {
          'declined' => 'call.declined',
          'noAnswer' => 'call.noAnswer',
          'missed' => 'call.missed',
          'failed' => 'call.failed',
          'micDenied' => 'call.micDenied',
          _ => 'call.ended',
        });
        if (st.outcome == 'failed' || st.outcome == 'micDenied') color = c.danger;
      case CallPhase.idle:
        text = '';
    }
    return Semantics(
      liveRegion: true,
      child: Text(text, key: const ValueKey('call-status'), textAlign: TextAlign.center, style: context.type.titleM.copyWith(color: color, fontWeight: FontWeight.w500, fontFeatures: const [FontFeature.tabularFigures()])),
    );
  }
}

class _RoundAction extends StatelessWidget {
  const _RoundAction({super.key, required this.icon, required this.label, required this.bg, required this.fg, required this.onTap, this.border = false, this.selected});
  final IconData icon;
  final String label;
  final Color bg, fg;
  final FutureOr<void> Function() onTap;
  final bool border;
  final bool? selected;
  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    return Semantics(
      button: true,
      toggled: selected,
      label: label,
      excludeSemantics: true,
      child: PressableLink(
        onTap: onTap,
        haptic: true,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 68,
            height: 68,
            decoration: BoxDecoration(shape: BoxShape.circle, color: bg, border: border ? Border.all(color: c.hairline) : null),
            alignment: Alignment.center,
            child: Icon(icon, size: 26, color: fg),
          ),
          const SizedBox(height: SwSpace.s2),
          Text(label, style: context.type.caption.copyWith(color: c.muted)),
        ]),
      ),
    );
  }
}

/// Gold rings that pulse out from the avatar while a call rings; still rings under Reduce Motion.
class PulseRings extends StatefulWidget {
  const PulseRings({super.key, required this.active, required this.child, this.size = 220});
  final bool active;
  final Widget child;
  final double size;
  @override
  State<PulseRings> createState() => _PulseRingsState();
}

class _PulseRingsState extends State<PulseRings> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 2200));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(PulseRings old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    final run = widget.active && !context.reduceMotion;
    if (run && !_c.isAnimating) _c.repeat();
    if (!run && _c.isAnimating) _c.stop();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final gold = context.sw.accent;
    final still = context.reduceMotion;
    return SizedBox.square(
      dimension: widget.size,
      child: Stack(alignment: Alignment.center, children: [
        if (widget.active)
          Positioned.fill(
            child: AnimatedBuilder(
              animation: _c,
              builder: (context, _) => CustomPaint(painter: _RingsPainter(still ? null : _c.value, gold)),
            ),
          ),
        widget.child,
      ]),
    );
  }
}

class _RingsPainter extends CustomPainter {
  _RingsPainter(this.t, this.color);
  final double? t; // null: still rings (Reduce Motion)
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final centre = size.center(Offset.zero);
    const inner = 58.0;
    final outer = size.shortestSide / 2;
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    if (t == null) {
      for (final (f, a) in [(0.35, 0.35), (0.75, 0.18)]) {
        canvas.drawCircle(centre, inner + (outer - inner) * f, p..color = color.withValues(alpha: a));
      }
      return;
    }
    for (var i = 0; i < 3; i++) {
      final f = (t! + i / 3) % 1.0;
      final eased = Curves.easeOut.transform(f);
      canvas.drawCircle(centre, inner + (outer - inner) * eased, p..color = color.withValues(alpha: (1 - f) * 0.55));
    }
    canvas.drawCircle(centre, inner + 4, Paint()..color = color.withValues(alpha: 0.10 + 0.06 * math.sin(t! * math.pi * 2).abs()));
  }

  @override
  bool shouldRepaint(_RingsPainter old) => old.t != t || old.color != color;
}

/// The call button's choice: "Call in app" (free over data) or "Phone call" (airtime, `tel:`). With in-app calls
/// switched off it goes straight to the dialer. [to]: customer | rider | staff.
Future<void> showCallOptions(BuildContext context, WidgetRef ref, {required String orderId, required String to, required String name, String? phone}) async {
  final s = ref.s;
  final ctl = ref.read(callControllerProvider.notifier);
  Future<void> go(bool native) async {
    try {
      await ctl.start(orderId: orderId, to: to, name: name, phone: phone, native: native);
    } on ApiException catch (e) {
      if (context.mounted) showSwToast(context, e.code == 'call_unavailable' ? s('call.unavailable') : e.message, error: true);
    }
  }

  if (ref.read(configProvider).value?.obj('calls')?.str('provider') != 'livekit') return go(true);
  final native = await showSwSheet<bool>(
    context,
    title: s('call.choose', {'name': name}),
    builder: (ctx) => Padding(
      padding: const EdgeInsets.fromLTRB(SwSpace.s3, SwSpace.s2, SwSpace.s3, SwSpace.s5),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        _CallOption(key: const ValueKey('call-option-app'), icon: Ic.phone, title: s('call.inApp'), hint: s('call.inAppHint'), gold: true, onTap: () => Navigator.pop(ctx, false)),
        _CallOption(key: const ValueKey('call-option-phone'), icon: Ic.smartphone, title: s('call.phone'), hint: [?phone, s('call.phoneHint')].join(' · '), onTap: () => Navigator.pop(ctx, true)),
      ]),
    ),
  );
  if (native != null) await go(native);
}

class _CallOption extends StatelessWidget {
  const _CallOption({super.key, required this.icon, required this.title, required this.hint, required this.onTap, this.gold = false});
  final IconData icon;
  final String title, hint;
  final VoidCallback onTap;
  final bool gold;
  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    return PressableLink(
      onTap: onTap,
      semanticLabel: '$title, $hint',
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: SwSpace.s2, vertical: SwSpace.s3),
        child: Row(children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(shape: BoxShape.circle, color: gold ? c.accent : c.surface, border: gold ? null : Border.all(color: c.hairline)),
            alignment: Alignment.center,
            child: Icon(icon, size: 20, color: gold ? c.onAccent : c.ink),
          ),
          const SizedBox(width: SwSpace.s4),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: context.type.titleM),
              Text(hint, style: context.type.caption.copyWith(color: c.muted, fontFeatures: const [FontFeature.tabularFigures()])),
            ]),
          ),
          Icon(Ic.chevronRight, size: 18, color: c.subtle),
        ]),
      ),
    );
  }
}
