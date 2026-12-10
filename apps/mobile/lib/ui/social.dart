import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/design/theme.dart';
import 'package:roj_flutter/l10n/strings.dart';

/// Where a story / clip / post came from. Editorial = made in Admin (gold ring, no badge).
enum SocialSource { editorial, instagram, whatsapp, facebook }

SocialSource sourceOf(Json? j) => switch (j?.strN('source')) {
      'instagram' => SocialSource.instagram,
      'whatsapp' => SocialSource.whatsapp,
      'facebook' => SocialSource.facebook,
      _ => SocialSource.editorial,
    };

extension SocialSourceColors on SocialSource {
  /// Gradient stops for the ring (editorial → the gold accent, solid).
  List<Color> ring(SwColors c) => switch (this) {
        SocialSource.instagram => SwSourceGradients.instagramRing,
        SocialSource.whatsapp => SwSourceGradients.whatsappRing,
        SocialSource.facebook => SwSourceGradients.facebookRing,
        SocialSource.editorial => [c.accent, c.accent],
      };

  /// Solid colour for thin accents (the viewer's progress underline).
  Color solid(SwColors c) => switch (this) {
        SocialSource.instagram => c.instagramRing,
        SocialSource.whatsapp => c.whatsappRing,
        SocialSource.facebook => c.facebookRing,
        SocialSource.editorial => c.accent,
      };

  /// Localised source name ("Instagram", "Facebook", "WhatsApp").
  String nameKey() => switch (this) {
        SocialSource.facebook => 'social.facebook',
        SocialSource.whatsapp => 'social.whatsapp',
        _ => 'social.instagram',
      };

  /// "View on Instagram" / "View on Facebook".
  String viewOnKey() => this == SocialSource.facebook ? 'social.viewOnFacebook' : 'social.viewOnInstagram';
}

/// "2h", "5m", "3d" — compact, like social apps (localised).
String socialAgo(S s, String? iso) {
  final t = iso == null ? null : DateTime.tryParse(iso);
  if (t == null) return '';
  final d = DateTime.now().difference(t);
  if (d.inMinutes < 1) return s('social.ago.now');
  if (d.inHours < 1) return s('social.ago.m', {'count': d.inMinutes});
  if (d.inDays < 1) return s('social.ago.h', {'count': d.inHours});
  return s('social.ago.d', {'count': d.inDays});
}

Future<void> openPermalink(String? url) async {
  if (url == null || url.isEmpty) return;
  await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
}

/* ------------------------------------------------------------------ badge */

/// Tiny round source badge: ring gradient fill, 2 dp canvas border, minimal white glyph (generic shapes, no logo files).
class SourceBadge extends StatelessWidget {
  const SourceBadge(this.source, {super.key, this.size = 16, this.border = true});
  final SocialSource source;
  final double size;
  final bool border;

  @override
  Widget build(BuildContext context) {
    if (source == SocialSource.editorial) return const SizedBox.shrink();
    final c = context.sw;
    return Semantics(
      label: context.s(source.nameKey()),
      child: SizedBox.square(dimension: size, child: CustomPaint(painter: _BadgePainter(source, source.ring(c), border ? c.canvas : null))),
    );
  }
}

class _BadgePainter extends CustomPainter {
  _BadgePainter(this.source, this.stops, this.border);
  final SocialSource source;
  final List<Color> stops;
  final Color? border;

  @override
  void paint(Canvas canvas, Size size) {
    final r = size.width / 2;
    final o = Offset(r, r);
    if (border != null) canvas.drawCircle(o, r, Paint()..color = border!);
    final inner = border != null ? r - size.width * 0.125 : r;
    final rect = Rect.fromCircle(center: o, radius: inner);
    canvas.drawCircle(o, inner, Paint()..shader = LinearGradient(begin: Alignment.bottomLeft, end: Alignment.topRight, colors: stops).createShader(rect));
    final u = inner / 6.6; // glyph unit (designed on a 16-unit box, inner radius 6.6)
    final white = Paint()
      ..color = const Color(0xFFFFFFFF)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1 * u
      ..strokeJoin = StrokeJoin.round;
    Offset p(double x, double y) => Offset(o.dx + (x - 8) * u, o.dy + (y - 8) * u);
    if (source == SocialSource.instagram) {
      canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromPoints(p(4.6, 4.6), p(11.4, 11.4)), Radius.circular(2 * u)), white);
      canvas.drawCircle(o, 1.6 * u, white);
      canvas.drawCircle(p(10.1, 5.9), 0.45 * u, Paint()..color = const Color(0xFFFFFFFF));
    } else if (source == SocialSource.facebook) {
      // A plain lower-case "f": stem with a rounded top, and the crossbar.
      final f = Path()
        ..moveTo(p(9.9, 4.5).dx, p(9.9, 4.5).dy)
        ..lineTo(p(9.1, 4.5).dx, p(9.1, 4.5).dy)
        ..cubicTo(p(8.0, 4.5).dx, p(8.0, 4.5).dy, p(7.4, 5.2).dx, p(7.4, 5.2).dy, p(7.4, 6.3).dx, p(7.4, 6.3).dy)
        ..lineTo(p(7.4, 12.2).dx, p(7.4, 12.2).dy)
        ..moveTo(p(6.3, 7.9).dx, p(6.3, 7.9).dy)
        ..lineTo(p(9.7, 7.9).dx, p(9.7, 7.9).dy);
      canvas.drawPath(f, white..strokeWidth = 1.3 * u..strokeCap = StrokeCap.round);
    } else {
      final bubble = Path()
        ..addArc(Rect.fromCircle(center: o, radius: 3.8 * u), math.pi * 0.62, math.pi * 1.76);
      canvas.drawPath(bubble, white);
      // Tail toward bottom-left.
      final tail = Path()
        ..moveTo(p(5.3, 10.3).dx, p(5.3, 10.3).dy)
        ..lineTo(p(4.4, 11.8).dx, p(4.4, 11.8).dy)
        ..lineTo(p(6.2, 11.3).dx, p(6.2, 11.3).dy);
      canvas.drawPath(tail, white);
      // Handset.
      final hand = Paint()..color = const Color(0xFFFFFFFF);
      canvas.drawCircle(p(6.9, 6.8), 0.55 * u, hand);
      canvas.drawCircle(p(9.2, 9.1), 0.55 * u, hand);
      canvas.drawLine(p(6.9, 6.8), p(9.2, 9.1), white..strokeWidth = 0.9 * u);
    }
  }

  @override
  bool shouldRepaint(_BadgePainter old) => old.source != source || old.border != border;
}

/* ------------------------------------------------------------------ ring */

/// 2.5 dp ring + 2.5 dp canvas gap around [child] (a circle). Unseen social rings slowly rotate their gradient
/// (360° / 6 s) unless Reduce Motion is on; [TickerMode] pauses it offscreen. Seen → hairline for every source.
class SourceRing extends StatefulWidget {
  const SourceRing({super.key, required this.source, required this.seen, required this.child, this.width = 2.5, this.gap = 2.5});
  final SocialSource source;
  final bool seen;
  final Widget child;
  final double width;
  final double gap;

  @override
  State<SourceRing> createState() => _SourceRingState();
}

class _SourceRingState extends State<SourceRing> with SingleTickerProviderStateMixin {
  late final AnimationController _spin = AnimationController(vsync: this, duration: const Duration(seconds: 6));

  bool get _animate => !widget.seen && widget.source != SocialSource.editorial;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(SourceRing old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    if (_animate && !context.reduceMotion) {
      if (!_spin.isAnimating) _spin.repeat();
    } else {
      _spin.stop();
    }
  }

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    return AnimatedBuilder(
      animation: _spin,
      child: Padding(padding: EdgeInsets.all(widget.width + widget.gap), child: widget.child),
      builder: (context, child) => CustomPaint(
        painter: _RingPainter(colors: widget.seen ? [c.hairline, c.hairline] : widget.source.ring(c), turn: _spin.value, width: widget.seen ? 1.5 : widget.width, sweep: widget.source != SocialSource.editorial),
        child: child,
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter({required this.colors, required this.turn, required this.width, required this.sweep});
  final List<Color> colors;
  final double turn;
  final double width;
  final bool sweep;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final r = math.min(size.width, size.height) / 2 - width / 2;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..isAntiAlias = true;
    if (sweep && colors.length > 2) {
      paint.shader = SweepGradient(colors: [...colors, colors.first], transform: GradientRotation(turn * 2 * math.pi + math.pi * 0.75)).createShader(rect);
    } else if (colors.first != colors.last) {
      paint.shader = LinearGradient(begin: Alignment.bottomLeft, end: Alignment.topRight, colors: colors, transform: GradientRotation(turn * 2 * math.pi)).createShader(rect);
    } else {
      paint.color = colors.first;
    }
    canvas.drawCircle(rect.center, r, paint);
  }

  @override
  bool shouldRepaint(_RingPainter old) => old.turn != turn || old.colors != colors || old.width != width;
}

/* ------------------------------------------------------------------ caption */

/// Caption with hashtags dimmed, clamped to [maxLines] with a "more" toggle.
class SocialCaption extends StatefulWidget {
  const SocialCaption(this.text, {super.key, this.maxLines = 3, required this.style, required this.dim, this.expandable = true});
  final String text;
  final int maxLines;
  final TextStyle style;
  final Color dim;
  final bool expandable;

  @override
  State<SocialCaption> createState() => _SocialCaptionState();
}

class _SocialCaptionState extends State<SocialCaption> {
  bool _open = false;
  static final _tag = RegExp(r'([#@][\wÀ-ɏ]+)');

  List<InlineSpan> _spans() {
    final out = <InlineSpan>[];
    var i = 0;
    for (final m in _tag.allMatches(widget.text)) {
      if (m.start > i) out.add(TextSpan(text: widget.text.substring(i, m.start)));
      out.add(TextSpan(text: m[0], style: TextStyle(color: widget.dim)));
      i = m.end;
    }
    if (i < widget.text.length) out.add(TextSpan(text: widget.text.substring(i)));
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final s = context.s;
    final span = TextSpan(style: widget.style, children: _spans());
    if (!widget.expandable) return Text.rich(span, maxLines: widget.maxLines, overflow: TextOverflow.ellipsis);
    return LayoutBuilder(builder: (context, box) {
      final tp = TextPainter(text: span, maxLines: widget.maxLines, textDirection: Directionality.of(context), textScaler: MediaQuery.textScalerOf(context))..layout(maxWidth: box.maxWidth);
      final overflows = tp.didExceedMaxLines;
      return AnimatedSize(
        duration: context.reduceMotion ? Duration.zero : SwMotion.base,
        curve: SwMotion.atelier,
        alignment: Alignment.topCenter,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          if (_open)
            // Long captions scroll inside a capped box so they never push the viewer's chrome off screen.
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.45),
              child: SingleChildScrollView(child: Text.rich(span)),
            )
          else
            Text.rich(span, maxLines: widget.maxLines, overflow: TextOverflow.ellipsis),
          if (overflows || _open)
            Text.rich(
              TextSpan(
                text: s(_open ? 'social.less' : 'social.more'),
                style: widget.style.copyWith(color: widget.dim, fontWeight: FontWeight.w600),
                recognizer: TapGestureRecognizer()..onTap = () => setState(() => _open = !_open),
              ),
            ),
        ]),
      );
    });
  }
}

/* ------------------------------------------------------------------ frosted pill */

/// Small frosted pill for dark media (slide counters, "Shop · 2", source chips).
class FrostedPill extends StatelessWidget {
  const FrostedPill({super.key, required this.child, this.padding = const EdgeInsets.symmetric(horizontal: SwSpace.s2, vertical: 3)});
  final Widget child;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    const on = SwColors.dark;
    return ClipRRect(
      borderRadius: BorderRadius.circular(SwRadius.full),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
        child: DecoratedBox(
          decoration: BoxDecoration(color: on.canvas.withValues(alpha: 0.38), borderRadius: BorderRadius.circular(SwRadius.full)),
          child: Padding(padding: padding, child: DefaultTextStyle.merge(style: context.type.labelS.copyWith(color: on.ink), child: child)),
        ),
      ),
    );
  }
}

/// Runs [onIdle] once after [delay] unless cancelled; used for the one-shot carousel hint.
class IdleOnce {
  Timer? _t;
  bool _done = false;
  void schedule(Duration delay, VoidCallback onIdle) {
    if (_done) return;
    _t?.cancel();
    _t = Timer(delay, () {
      _done = true;
      onIdle();
    });
  }

  void cancel() => _t?.cancel();
}

/// Bubble label: Instagram → @handle, Facebook → the Page name, WhatsApp → "WhatsApp", editorial → its title.
String storyLabel(S s, Json st) => switch (sourceOf(st)) {
      SocialSource.facebook => st.obj('account')?.strN('name') ?? (st.str('title').isNotEmpty ? st.str('title') : s('social.facebook')),
      SocialSource.instagram => st.obj('account')?.strN('handle') != null ? '@${st.obj('account')!.str('handle')}' : st.str('title'),
      SocialSource.whatsapp => s('social.whatsapp'),
      SocialSource.editorial => st.str('title'),
    };
