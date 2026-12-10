import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../design/theme.dart';
import 'brand.dart';

/// The store name where the app used to print "SMARTWEAR": same text style, same letter-spacing, same box.
///
/// * Room Of Jeans — "ROOM OF JEANS" in gold:
///   - an entrance: the letters fade in one after another while the word rises 6 dp out of a soft blur;
///   - a slow highlight that travels across the letters (one sweep every [RojGold.sweep]);
///   - every few seconds a bright glint passes over the word, like light catching a gold foil.
///   Deep gold on light surfaces, bright gold on dark ones and over photos ([onPhoto]). Still (no entrance, sweep or
///   glint) with Reduce Motion; the tickers pause offstage (TickerMode) and in the background.
/// * Atelier (classic) — the plain upper-case name in [style], exactly as before.
///
/// With [fit] (default) the word scales down to the width it is given instead of being cut off.
class BrandWordmark extends StatefulWidget {
  const BrandWordmark({super.key, required this.style, this.onPhoto = false, this.fit = true});

  /// The style the screen already used for its wordmark (font, size, spacing, colour for the classic brand).
  final TextStyle style;
  final bool onPhoto;
  final bool fit;

  @override
  State<BrandWordmark> createState() => _BrandWordmarkState();
}

class _BrandWordmarkState extends State<BrandWordmark> with TickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: RojGold.sweep);
  late final AnimationController _intro = AnimationController(vsync: this, duration: const Duration(milliseconds: 1300));
  late final AnimationController _glint = AnimationController(vsync: this, duration: const Duration(milliseconds: 5200));
  bool _introStarted = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final run = BrandScope.of(context).isRoj && !context.reduceMotion;
    if (run && !_c.isAnimating) {
      _c.repeat();
      _glint.repeat();
    }
    if (!run && _c.isAnimating) {
      _c.stop();
      _glint.stop();
    }
    if (!_introStarted) {
      _introStarted = true;
      if (run) {
        _intro.forward();
      } else {
        _intro.value = 1;
      }
    } else if (!run) {
      _intro.value = 1;
    }
  }

  @override
  void dispose() {
    _c.dispose();
    _intro.dispose();
    _glint.dispose();
    super.dispose();
  }

  Widget _fit(Widget w) => widget.fit ? FittedBox(fit: BoxFit.scaleDown, alignment: AlignmentDirectional.centerStart, child: w) : w;

  @override
  Widget build(BuildContext context) {
    final brand = BrandScope.of(context);
    final name = brand.name.toUpperCase();
    if (!brand.isRoj) return _fit(Text(name, style: widget.style, maxLines: 1, overflow: TextOverflow.fade, softWrap: false));
    final dark = widget.onPhoto || Theme.of(context).brightness == Brightness.dark;
    final ramp = dark ? RojGold.rampBright : RojGold.rampDeep;
    final glint = dark ? const Color(0xFFFFF6DA) : const Color(0xFFF0D184);
    final n = name.length;
    // Letters arrive one after another (alpha only, so the gold shader keeps painting them), then stay.
    final letters = AnimatedBuilder(
      animation: _intro,
      builder: (context, _) {
        final t = _intro.value;
        if (t >= 1) return Text(name, style: widget.style, maxLines: 1, softWrap: false);
        final rise = Curves.easeOutCubic.transform((t / 0.75).clamp(0.0, 1.0));
        return Transform.translate(
          offset: Offset(0, 6 * (1 - rise)),
          child: ImageFiltered(
            imageFilter: ImageFilter.blur(sigmaX: 3 * (1 - rise), sigmaY: 3 * (1 - rise)),
            child: Text.rich(
              TextSpan(
                children: [
                  for (var i = 0; i < n; i++)
                    TextSpan(
                      text: name[i],
                      style: TextStyle(color: Colors.black.withValues(alpha: Curves.easeOut.transform(((t - 0.45 * i / n) / 0.55).clamp(0.0, 1.0)))),
                    ),
                ],
              ),
              style: widget.style,
              maxLines: 1,
              softWrap: false,
            ),
          ),
        );
      },
    );
    // The gradient is two text-widths wide and repeats, so sliding it by one width loops seamlessly.
    final gold = AnimatedBuilder(
      animation: _c,
      builder: (context, child) => ShaderMask(
        blendMode: BlendMode.srcIn,
        shaderCallback: (r) => LinearGradient(colors: [...ramp, ...ramp.skip(1)], tileMode: TileMode.repeated, transform: _Slide(_c.value)).createShader(Rect.fromLTWH(0, 0, r.width * 2, r.height)),
        child: child,
      ),
      child: letters,
    );
    // The glint: a slanted bright band crossing the word in the first ~22 % of each cycle, painted only on the letters.
    final shine = AnimatedBuilder(
      animation: _glint,
      builder: (context, child) {
        final p = _glint.value / 0.22;
        if (p >= 1 || !_glint.isAnimating) return child!;
        final x = -0.4 + 1.8 * Curves.easeInOutSine.transform(p);
        return ShaderMask(
          blendMode: BlendMode.srcATop,
          shaderCallback: (r) => LinearGradient(
            begin: const Alignment(-1, -0.6),
            end: const Alignment(1, 0.6),
            colors: [glint.withValues(alpha: 0), glint.withValues(alpha: 0.95), glint.withValues(alpha: 0)],
            stops: [(x - 0.14).clamp(0.0, 1.0), x.clamp(0.0, 1.0), (x + 0.14).clamp(0.0, 1.0)],
          ).createShader(r),
          child: child,
        );
      },
      child: gold,
    );
    return Semantics(
      label: brand.name,
      excludeSemantics: true,
      child: _fit(RepaintBoundary(child: shine)),
    );
  }
}

class _Slide extends GradientTransform {
  const _Slide(this.t);
  final double t;
  @override
  Matrix4 transform(Rect bounds, {TextDirection? textDirection}) => Matrix4.translationValues(-bounds.width * t, 0, 0);
}
