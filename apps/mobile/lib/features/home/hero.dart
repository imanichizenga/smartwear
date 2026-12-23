import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:roj_flutter/core/api.dart';
import '../../state/providers.dart';
import 'package:roj_flutter/design/theme.dart';
import 'package:roj_flutter/ui/kit.dart';
import 'package:roj_flutter/l10n/strings.dart';
import '../shared/nav.dart';
import 'hero_film.dart';

/// Prefs key: the one-time swipe hint (the active slide nudges left and back) has played.
const heroPeekedPref = 'sw.heroPeeked';

/// Home hero: one full-width slide at a time inside the page margins (the neighbour is off-screen at rest and only
/// shows during a swipe), looping forever (last → first without rewinding). Segmented progress bars fill over the
/// admin's `autoAdvanceMs` like stories; the active photo zooms slowly (Ken Burns, 1.00 → 1.06) and its type staggers
/// in each time it settles. Auto-advance pauses while a finger is down, while the hero is off-screen, while the app is
/// in the background, and under Reduce Motion (which also drops the zoom and the nudge).
class HomeHero extends ConsumerStatefulWidget {
  const HomeHero({super.key, required this.items, required this.autoAdvance, this.covers = const {}});
  final Map<String, Json> covers;
  final List<Json> items;
  final Duration autoAdvance;
  @override
  ConsumerState<HomeHero> createState() => _HomeHeroState();
}

class _HomeHeroState extends ConsumerState<HomeHero> with TickerProviderStateMixin {
  static const _zoom = 0.06;
  static const _idleZoom = Duration(seconds: 7);

  int get _n => widget.items.length;
  bool get _loops => _n > 1;
  bool get _auto => widget.autoAdvance > Duration.zero && _n > 1;

  // Infinite pages: start deep enough that swiping back never runs out.
  late final int _origin = _loops ? _n * 1000 : 0;
  late final PageController _page = PageController(initialPage: _origin);
  late int _active = _origin;

  /// Drives both the active progress bar and the Ken Burns zoom of the active photo.
  late final AnimationController _clock = AnimationController(vsync: this, duration: _auto ? widget.autoAdvance : _idleZoom)..addStatusListener(_onClock);
  late final AnimationController _peek = AnimationController(vsync: this, duration: const Duration(milliseconds: 600));

  /// The zoom a slide had when it left, so it doesn't snap back while it slides away.
  final Map<int, double> _frozen = {};

  final _playing = ValueNotifier(false);
  bool? _paused;
  bool _visibleRoute = true;
  bool get _stopped => _paused ?? _reduce;
  bool get _hasFilms => widget.items.any((b) => b.obj('media')?.str('type') == 'VIDEO');
  Duration get _transition => _hasFilms ? const Duration(milliseconds: 650) : SwMotion.slow;
  bool _held = false;
  bool _onScreen = true;
  bool _foreground = true;
  late final AppLifecycleListener _life = AppLifecycleListener(onStateChange: (s) {
    _foreground = s == AppLifecycleState.resumed;
    _sync();
  });
  ScrollPosition? _scroll;
  Timer? _peekTimer;

  bool get _reduce => context.reduceMotion;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _life; // start listening
    _visibleRoute = TickerMode.valuesOf(context).enabled && (ModalRoute.isCurrentOf(context) ?? true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _checkOnScreen();
    });
    final s = Scrollable.maybeOf(context)?.position;
    if (s != _scroll) {
      _scroll?.removeListener(_checkOnScreen);
      _scroll = s?..addListener(_checkOnScreen);
    }
    _sync();
    if (_peekTimer == null && _loops && !_reduce && !_hasFilms) {
      final prefs = ref.read(prefsProvider);
      if (prefs.getBool(heroPeekedPref) != true) {
        prefs.setBool(heroPeekedPref, true);
        _peekTimer = Timer(const Duration(milliseconds: 900), () {
          if (mounted && !_held) _peek.forward(from: 0);
        });
      }
    }
  }

  @override
  void dispose() {
    _peekTimer?.cancel();
    _scroll?.removeListener(_checkOnScreen);
    _life.dispose();
    _playing.dispose();
    _clock.dispose();
    _peek.dispose();
    _page.dispose();
    super.dispose();
  }

  void _checkOnScreen() {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.attached || !box.hasSize) return;
    final top = box.localToGlobal(Offset.zero).dy;
    final h = box.size.height;
    final screen = MediaQuery.sizeOf(context).height;
    final seen = (math.min(top + h, screen) - math.max(top, 0)).clamp(0, h) / math.max(1, h);
    final on = seen > 0.25;
    if (on != _onScreen) {
      _onScreen = on;
      _sync();
    }
  }

  /// Runs or holds the clock: the zoom (and, with auto-advance, the progress) only moves while nothing pauses it.
  void _sync() {
    if (!mounted) return;
    final run = !_stopped && !_held && _onScreen && _foreground && _visibleRoute;
    _playing.value = run;
    if (run && !_clock.isAnimating && !_clock.isCompleted) {
      _clock.forward();
    } else if (!run && _clock.isAnimating) {
      _clock.stop();
    }
  }

  void _onClock(AnimationStatus s) {
    if (s == AnimationStatus.completed && _auto && _page.hasClients && _reduce) {
      _page.jumpToPage(_active + 1);
      return;
    }
    if (s == AnimationStatus.completed && _auto && _page.hasClients) _page.animateToPage(_active + 1, duration: _transition, curve: SwMotion.atelier);
  }

  void _onPage(int p) {
    if (p == _active) return;
    _frozen[_active] = 1 + _zoom * _clock.value;
    final back = _frozen.remove(p);
    _frozen.removeWhere((k, _) => (k - p).abs() > 1);
    setState(() => _active = p);
    // A slide swiped straight back resumes where its zoom stood; anything else starts afresh.
    _clock.value = _hasFilms || back == null ? 0 : ((back - 1) / _zoom).clamp(0.0, 1.0);
    _sync();
  }

  void _goToSlide(int i) {
    final cur = _active % _n;
    var d = i - cur;
    if (d > _n / 2) d -= _n;
    if (d < -_n / 2) d += _n;
    if (d == 0) return;
    if (_reduce) {
      _page.jumpToPage(_active + d);
    } else {
      _page.animateToPage(_active + d, duration: _transition, curve: SwMotion.atelier);
    }
  }

  void _hold(bool v) {
    if (_held == v) return;
    _held = v;
    _sync();
  }

  @override
  Widget build(BuildContext context) {
    final w = MediaQuery.sizeOf(context).width;
    if (_n == 0) return const SizedBox.shrink();
    final width = w - SwSpace.s5 * 2;
    final h = _hasFilms ? math.min(width * 1.5, MediaQuery.sizeOf(context).height * 0.78) : width * 5 / 4;
    final reduce = _reduce;
    return Padding(
      padding: const EdgeInsets.only(top: SwSpace.s6),
      child: Column(children: [
        Listener(
          onPointerDown: (_) => _hold(true),
          onPointerUp: (_) => _hold(false),
          onPointerCancel: (_) => _hold(false),
          child: SizedBox(
            height: h,
            child: Stack(fit: StackFit.expand, children: [
              PageView.builder(
                key: const ValueKey('home-hero'),
                controller: _page,
                onPageChanged: _onPage,
                itemCount: _loops ? null : 1,
                itemBuilder: (context, p) {
                  final b = widget.items[p % _n];
                  final media = b.obj('media');
                  final film = media != null && media.str('type') == 'VIDEO';
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: SwSpace.s5),
                    child: PressableLink(
                      semanticLabel: b.str('title'),
                      onTap: () => openLink(context, b.obj('link'), title: b.str('title')),
                      child: AnimatedBuilder(
                        animation: Listenable.merge([_page, _clock, _peek]),
                        child: film ? HeroFilm(
                          key: ValueKey(media.str('url')),
                          media: media,
                          photo: widget.covers[media.str('id')],
                          playing: _playing,
                          selected: p == _active,
                        ) : null,
                        builder: (context, filmLayer) {
                          final at = _page.hasClients && _page.position.haveDimensions ? (_page.page ?? _active.toDouble()) : _active.toDouble();
                          final offset = at - p;
                          final active = p == _active;
                          final zoom = reduce ? 1.0 : (active ? 1 + _zoom * _clock.value : (_frozen[p] ?? 1.0));
                          final nudge = active && !reduce ? -24 * math.sin(math.pi * _peek.value) : 0.0;
                          return Transform.translate(
                            offset: Offset(nudge, 0),
                            child: HeroCard(
                              banner: b,
                              film: filmLayer,
                              parallax: reduce ? 0 : offset.clamp(-1.0, 1.0),
                              zoom: zoom,
                              live: active && offset.abs() < 0.02,
                              slide: p % _n,
                            ),
                          );
                        },
                      ),
                    ),
                  );
                },
              ),
              if (_hasFilms)
                Positioned(
                  right: SwSpace.s5 + SwSpace.s3,
                  top: SwSpace.s3,
                  child: IconButton(
                    key: const ValueKey('hero-playback'),
                    tooltip: context.s(_stopped ? 'rapp.replay.play' : 'rapp.replay.pause'),
                    style: IconButton.styleFrom(backgroundColor: const Color(0x88000000), foregroundColor: Colors.white, minimumSize: const Size.square(46)),
                    icon: Icon(_stopped ? Ic.play : Ic.pause, size: 18),
                    onPressed: () {
                      setState(() => _paused = !_stopped);
                      _sync();
                    },
                  ),
                ),
            ]),
          ),
        ),
        if (_n > 1)
          Padding(
            padding: const EdgeInsets.only(top: SwSpace.s4),
            child: Center(
              child: SizedBox(
                width: math.min(200, w - SwSpace.s5 * 2),
                child: AnimatedBuilder(
                  animation: _clock,
                  builder: (context, _) => _Progress(n: _n, index: _active % _n, fill: _auto && (!reduce || _paused == false) ? _clock.value : 1, titles: [for (final b in widget.items) b.str('title')], onTap: _goToSlide),
                ),
              ),
            ),
          ),
      ]),
    );
  }
}

/// One bar per slide, 2 dp tall with 4 dp gaps: finished bars ink, upcoming hairline, the active one filling.
class _Progress extends StatelessWidget {
  const _Progress({required this.n, required this.index, required this.fill, required this.titles, required this.onTap});
  final int n;
  final int index;
  final double fill;
  final List<String> titles;
  final ValueChanged<int> onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    return Row(children: [
      for (var i = 0; i < n; i++) ...[
        if (i > 0) const SizedBox(width: 4),
        Expanded(
          child: Semantics(
            button: true,
            selected: i == index,
            label: '${i + 1} / $n · ${titles[i]}',
            child: GestureDetector(
              key: ValueKey('hero-bar-$i'),
              behavior: HitTestBehavior.opaque,
              onTap: () => onTap(i),
              child: SizedBox(
                height: 16,
                child: Center(
                  child: Container(
                    height: 2,
                    color: c.hairline,
                    alignment: Alignment.centerLeft,
                    child: FractionallySizedBox(
                      key: ValueKey('hero-fill-$i'),
                      widthFactor: i < index ? 1 : (i == index ? fill.clamp(0.0, 1.0) : 0),
                      child: ColoredBox(color: c.ink, child: const SizedBox(height: 2, width: double.infinity)),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    ]);
  }
}

/// Editorial banner: the photograph stays clean; the type sits on a soft scrim at the foot.
class HeroCard extends StatelessWidget {
  const HeroCard({super.key, required this.banner, required this.parallax, this.zoom = 1, this.live = true, this.slide = 0, this.film});
  final Widget? film;
  final Json banner;
  final double parallax;
  final double zoom;

  /// True once the slide has settled: its type staggers in; false fades it out quickly.
  final bool live;
  final int slide;

  @override
  Widget build(BuildContext context) {
    const on = SwColors.dark;
    final b = banner;
    final lines = <Widget>[
      if (b.strN('eyebrow') != null) Text(caps(b.str('eyebrow')), style: context.type.label.copyWith(color: on.accent)),
      Padding(padding: const EdgeInsets.only(top: SwSpace.s2), child: Text(b.str('title'), style: context.type.displayL.copyWith(color: on.ink))),
      if (b.strN('subtitle') != null) Padding(padding: const EdgeInsets.only(top: SwSpace.s2), child: Text(b.str('subtitle'), style: context.type.bodyS.copyWith(color: on.ink.withValues(alpha: 0.82)))),
      if (b.strN('ctaLabel') != null)
        Padding(
          padding: const EdgeInsets.only(top: SwSpace.s4),
          child: Container(
            padding: film == null ? null : const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            decoration: film == null ? null : ShapeDecoration(color: on.ink, shape: const StadiumBorder()),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Text(caps(b.str('ctaLabel')), style: context.type.label.copyWith(color: film == null ? on.ink : on.canvas)),
              const SizedBox(width: SwSpace.s2),
              Icon(Ic.arrowRight, size: 16, color: film == null ? on.ink : on.canvas),
            ]),
          ),
        ),
    ];
    return ClipRRect(
      borderRadius: BorderRadius.circular(SwRadius.xs),
      child: Stack(fit: StackFit.expand, children: [
        film ?? Transform.translate(offset: Offset(parallax * -36, 0), child: Transform.scale(scale: 1.12 * zoom, child: SwImage(b.obj('media'), aspectRatio: null, radius: 0))),
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, stops: const [0.45, 1], colors: [on.canvas.withValues(alpha: 0), on.canvas.withValues(alpha: film == null ? 0.72 : 0.92)]),
          ),
        ),
        Positioned(
          left: SwSpace.s5,
          right: SwSpace.s5,
          bottom: SwSpace.s6,
          child: _HeroText(key: ValueKey('hero-text-$slide'), live: live, children: lines),
        ),
      ]),
    );
  }
}

/// The Reveal pattern for the hero's type: each line fades in and rises 10 dp, 60 ms apart, whenever [live] turns
/// on; it fades out in 120 ms when the slide leaves. Reduce Motion: a plain cross-fade.
class _HeroText extends StatefulWidget {
  const _HeroText({super.key, required this.live, required this.children});
  final bool live;
  final List<Widget> children;
  @override
  State<_HeroText> createState() => _HeroTextState();
}

class _HeroTextState extends State<_HeroText> with SingleTickerProviderStateMixin {
  static const _rise = 420;
  static const _stagger = 60;
  late final AnimationController _c = AnimationController(vsync: this, duration: Duration(milliseconds: _rise + _stagger * 3));
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (widget.live) _in();
  }

  void _in() {
    if (context.reduceMotion) {
      _c.value = 1;
    } else {
      _c.forward(from: 0);
    }
  }

  @override
  void didUpdateWidget(_HeroText old) {
    super.didUpdateWidget(old);
    if (widget.live && !old.live) _in();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final total = _c.duration!.inMilliseconds;
    return AnimatedOpacity(
      opacity: widget.live ? 1 : 0,
      duration: widget.live ? SwMotion.crossfade : const Duration(milliseconds: 120),
      curve: Curves.easeOut,
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, _) => Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          for (final (i, line) in widget.children.indexed)
            Builder(builder: (context) {
              final start = (i.clamp(0, 3) * _stagger) / total;
              final t = SwMotion.atelier.transform(((_c.value - start) / (_rise / total)).clamp(0.0, 1.0));
              return Opacity(opacity: t, child: Transform.translate(offset: Offset(0, 10 * (1 - t)), child: line));
            }),
        ]),
      ),
    );
  }
}
