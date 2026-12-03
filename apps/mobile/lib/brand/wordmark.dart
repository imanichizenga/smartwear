import 'package:flutter/material.dart';

import '../design/theme.dart';
import 'brand.dart';

/// The store name where the app used to print "SMARTWEAR": same text style, same letter-spacing, same box.
///
/// * Room Of Jeans — "ROOM OF JEANS" in gold with a slow highlight that travels across the letters (one sweep
///   every [RojGold.sweep]). Deep gold on light surfaces, bright gold on dark ones and over photos ([onPhoto]).
///   Still with Reduce Motion; the ticker pauses offstage (TickerMode) and in the background.
/// * Atelier (classic) — the plain upper-case name in [style], exactly as before.
class BrandWordmark extends StatefulWidget {
  const BrandWordmark({super.key, required this.style, this.onPhoto = false});

  /// The style the screen already used for its wordmark (font, size, spacing, colour for the classic brand).
  final TextStyle style;
  final bool onPhoto;

  @override
  State<BrandWordmark> createState() => _BrandWordmarkState();
}

class _BrandWordmarkState extends State<BrandWordmark> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: RojGold.sweep);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final run = BrandScope.of(context).isRoj && !context.reduceMotion;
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
    final brand = BrandScope.of(context);
    final text = Text(brand.name.toUpperCase(), style: widget.style, maxLines: 1, overflow: TextOverflow.fade, softWrap: false);
    if (!brand.isRoj) return text;
    final dark = widget.onPhoto || Theme.of(context).brightness == Brightness.dark;
    final ramp = dark ? RojGold.rampBright : RojGold.rampDeep;
    // The gradient is two text-widths wide and repeats, so sliding it by one width loops seamlessly.
    return Semantics(
      label: brand.name,
      excludeSemantics: true,
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: _c,
          builder: (context, child) => ShaderMask(
            blendMode: BlendMode.srcIn,
            shaderCallback: (r) => LinearGradient(
              colors: [...ramp, ...ramp.skip(1)],
              tileMode: TileMode.repeated,
              transform: _Slide(_c.value),
            ).createShader(Rect.fromLTWH(0, 0, r.width * 2, r.height)),
            child: child,
          ),
          child: text,
        ),
      ),
    );
  }
}

class _Slide extends GradientTransform {
  const _Slide(this.t);
  final double t;
  @override
  Matrix4 transform(Rect bounds, {TextDirection? textDirection}) => Matrix4.translationValues(-bounds.width * t, 0, 0);
}
