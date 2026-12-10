import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:roj_flutter/design/theme.dart';
import 'package:roj_flutter/ui/icons.dart';

/// Makes a horizontal rail say "there is more this way": the trailing edge fades out and a round chevron button
/// sits over it while content remains past that edge (a leading one appears once the rail has been scrolled).
/// The next chevron gives a short nudge when the rail first shows (still under Reduce Motion). Tapping a chevron
/// scrolls by ~80 % of the viewport.
///
/// [builder] must hand the given controller to its horizontal scrollable.
class RailScrollHint extends StatefulWidget {
  const RailScrollHint({super.key, required this.builder, this.arrowTop});

  final Widget Function(BuildContext context, ScrollController controller) builder;

  /// Centre of the chevrons from the top of the rail; defaults to the middle.
  final double? arrowTop;

  @override
  State<RailScrollHint> createState() => _RailScrollHintState();
}

class _RailScrollHintState extends State<RailScrollHint> with SingleTickerProviderStateMixin {
  final _c = ScrollController();
  late final AnimationController _nudge = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400));
  bool _before = false, _after = false;

  @override
  void initState() {
    super.initState();
    _c.addListener(_sync);
    WidgetsBinding.instance.addPostFrameCallback((_) => _sync());
  }

  void _sync() {
    if (!mounted || !_c.hasClients || !_c.position.hasContentDimensions) return;
    final p = _c.position;
    final before = p.extentBefore > 8, after = p.extentAfter > 8;
    if (after && !_after && !_before && !context.reduceMotion) _nudge.forward(from: 0);
    if (before != _before || after != _after) {
      setState(() {
        _before = before;
        _after = after;
      });
    }
  }

  void _go(int dir) {
    final p = _c.position;
    final to = (p.pixels + dir * p.viewportDimension * 0.8).clamp(p.minScrollExtent, p.maxScrollExtent);
    if (context.reduceMotion) {
      _c.jumpTo(to);
    } else {
      _c.animateTo(to, duration: const Duration(milliseconds: 420), curve: Curves.easeOutCubic);
    }
  }

  @override
  void dispose() {
    _c.dispose();
    _nudge.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final rail = NotificationListener<ScrollMetricsNotification>(
      onNotification: (_) {
        _sync();
        return false;
      },
      child: widget.builder(context, _c),
    );
    return LayoutBuilder(
      builder: (context, box) {
        final top = (widget.arrowTop ?? box.maxHeight / 2) - _RailArrow.size / 2;
        return Stack(
          children: [
            ShaderMask(
              blendMode: BlendMode.dstIn,
              shaderCallback: (r) => LinearGradient(
                colors: [if (_before) Colors.transparent else Colors.black, Colors.black, Colors.black, if (_after) Colors.transparent else Colors.black],
                stops: <double>[0, if (_before) 24 / r.width else 0, if (_after) 1 - 40 / r.width else 1, 1].map((s) => s.clamp(0.0, 1.0).toDouble()).toList(),
              ).createShader(r),
              child: rail,
            ),
            Positioned(
              left: SwSpace.s2,
              top: top,
              child: _RailArrow(visible: _before, icon: Ic.chevronLeft, label: 'Previous', onTap: () => _go(-1)),
            ),
            Positioned(
              right: SwSpace.s2,
              top: top,
              child: AnimatedBuilder(
                animation: _nudge,
                // Two short hops to the right, then rest.
                builder: (context, child) {
                  final t = _nudge.value;
                  final dx = t >= 1 || t == 0 ? 0.0 : 5 * (1 - t) * (0.5 - 0.5 * math.cos(t * 4 * math.pi));
                  return Transform.translate(offset: Offset(dx, 0), child: child);
                },
                child: _RailArrow(visible: _after, icon: Ic.chevronRight, label: 'More', onTap: () => _go(1)),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _RailArrow extends StatelessWidget {
  const _RailArrow({required this.visible, required this.icon, required this.label, required this.onTap});
  static const double size = 36;
  final bool visible;
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedOpacity(
        opacity: visible ? 1 : 0,
        duration: context.reduceMotion ? Duration.zero : const Duration(milliseconds: 200),
        child: Semantics(
          button: true,
          label: label,
          child: Material(
            color: c.surface.withValues(alpha: 0.94),
            shape: CircleBorder(side: BorderSide(color: c.hairline)),
            elevation: 3,
            shadowColor: Colors.black38,
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: onTap,
              child: SizedBox.square(
                dimension: size,
                child: Icon(icon, size: 20, color: c.ink),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
