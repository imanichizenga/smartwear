import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:video_player/video_player.dart';

import 'package:roj_flutter/brand/a_loader.dart';
import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/core/app_providers.dart' show sessionProvider;
import 'package:roj_flutter/design/theme.dart';
import 'package:roj_flutter/l10n/strings.dart';
import 'package:roj_flutter/ui/kit.dart';
import '../../ui/social.dart';
import 'video_sources.dart';
import '../home/home_screen.dart' show ProductRail;

/// Stories sound: muted until the shopper unmutes once, then remembered for the session.
final ValueNotifier<bool> storyMuted = ValueNotifier(true);

/// Full-screen stories: tap right/left to move, hold to pause (chrome hides), swipe sideways between groups
/// (cube), swipe down to close (drag-scale).
Future<void> openStory(BuildContext context, List<Json> stories, int index) {
  return Navigator.of(context, rootNavigator: true).push(PageRouteBuilder(
    opaque: false,
    barrierColor: SwColors.dark.canvas,
    pageBuilder: (_, _, _) => StoryViewer(stories: stories, start: index),
    transitionsBuilder: (_, a, _, child) => FadeTransition(opacity: a, child: ScaleTransition(scale: Tween(begin: 0.96, end: 1.0).animate(a), child: child)),
  ));
}

class StoryViewer extends ConsumerStatefulWidget {
  const StoryViewer({super.key, required this.stories, required this.start});
  final List<Json> stories;
  final int start;
  @override
  ConsumerState<StoryViewer> createState() => _StoryViewerState();
}

class _StoryViewerState extends ConsumerState<StoryViewer> {
  late final PageController _groups = PageController(initialPage: widget.start);
  late int _page = widget.start;
  double _drag = 0;

  void _close() {
    if (mounted) Navigator.of(context).maybePop();
  }

  void _toGroup(int i) {
    if (i < 0) return;
    if (i >= widget.stories.length) return _close();
    if (context.reduceMotion) {
      _groups.jumpToPage(i);
    } else {
      _groups.animateToPage(i, duration: const Duration(milliseconds: 300), curve: SwMotion.atelier);
    }
  }

  @override
  void dispose() {
    _groups.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduce = context.reduceMotion;
    final h = MediaQuery.sizeOf(context).height;
    final t = (_drag / h).clamp(0.0, 1.0);
    return Scaffold(
      backgroundColor: SwColors.dark.canvas.withValues(alpha: 1 - t * 0.8),
      body: GestureDetector(
        onVerticalDragUpdate: (d) => setState(() => _drag = math.max(0, _drag + d.delta.dy)),
        onVerticalDragEnd: (d) {
          if (_drag > 120 || (d.primaryVelocity ?? 0) > 700) return _close();
          setState(() => _drag = 0);
        },
        child: Transform.translate(
          offset: Offset(0, _drag),
          child: Transform.scale(
            scale: 1 - t * 0.15,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(_drag > 0 ? SwRadius.md : 0),
              child: PageView.builder(
                controller: _groups,
                itemCount: widget.stories.length,
                onPageChanged: (i) => setState(() => _page = i),
                itemBuilder: (context, i) => AnimatedBuilder(
                  animation: _groups,
                  child: _StoryGroup(
                    key: ValueKey(widget.stories[i].str('id')),
                    story: widget.stories[i],
                    active: i == _page,
                    onNextGroup: () => _toGroup(i + 1),
                    onPrevGroup: () => _toGroup(i - 1),
                    onClose: _close,
                  ),
                  builder: (context, child) {
                    final page = _groups.hasClients && _groups.position.haveDimensions ? (_groups.page ?? _page.toDouble()) : _page.toDouble();
                    final delta = i - page;
                    if (reduce) return Opacity(opacity: (1 - delta.abs()).clamp(0.0, 1.0), child: child);
                    // 3D cube: each face hinges on the edge it shares with its neighbour.
                    return Transform(
                      alignment: delta > 0 ? Alignment.centerLeft : Alignment.centerRight,
                      transform: Matrix4.identity()
                        ..setEntry(3, 2, 0.0012)
                        ..rotateY(-delta.clamp(-1.0, 1.0) * math.pi / 2),
                      child: child,
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/* ------------------------------------------------------------------ one story group */
class _StoryGroup extends ConsumerStatefulWidget {
  const _StoryGroup({super.key, required this.story, required this.active, required this.onNextGroup, required this.onPrevGroup, required this.onClose});
  final Json story;
  final bool active;
  final VoidCallback onNextGroup;
  final VoidCallback onPrevGroup;
  final VoidCallback onClose;
  @override
  ConsumerState<_StoryGroup> createState() => _StoryGroupState();
}

class _StoryGroupState extends ConsumerState<_StoryGroup> with SingleTickerProviderStateMixin {
  late final List<Json> _items = widget.story.list('items');
  int _item = 0;
  bool _held = false;
  VideoPlayerController? _video;
  VideoPlayerController? _nextVideo;
  int? _nextVideoFor;
  bool _videoFailed = false;
  bool _seenSent = false;
  late final AnimationController _progress = AnimationController(vsync: this)
    ..addStatusListener((s) {
      if (s == AnimationStatus.completed) _next();
    });

  Json get _current => _items.isEmpty ? const <String, dynamic>{} : _items[_item];
  bool _isVideo(Json it) => it.str('type') == 'VIDEO' || it.obj('media')?.str('type') == 'VIDEO';

  @override
  void initState() {
    super.initState();
    storyMuted.addListener(_onMute);
    // After the first frame: playback reads MediaQuery (preload size) and may pop the route.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.active) _start();
    });
  }

  @override
  void didUpdateWidget(_StoryGroup old) {
    super.didUpdateWidget(old);
    if (old.active != widget.active) {
      if (widget.active) {
        _start();
      } else {
        _progress.stop();
        _video?.pause();
      }
    }
  }

  void _start() {
    if (_items.isEmpty) return widget.onNextGroup();
    if (!_seenSent && ref.read(sessionProvider).signedIn) {
      _seenSent = true;
      ref.read(apiProvider).post<Json>('/stories/${widget.story.str('id')}/seen').ignore();
    }
    _play();
  }

  /// An item that expired while the viewer was open is skipped (the one already playing finishes first).
  bool _expired(Json it) {
    final e = DateTime.tryParse(it.str('expiresAt'));
    return e != null && e.isBefore(DateTime.now());
  }

  Future<void> _play() async {
    _progress.stop();
    _videoFailed = false;
    final it = _current;
    final old = _video;
    _video = null;
    old?.removeListener(_onVideo);
    if (old != null && !identical(old, _nextVideo)) unawaited(old.dispose());
    if (_isVideo(it)) {
      _progress.value = 0;
      VideoPlayerController? c;
      if (_nextVideoFor == _item && _nextVideo != null) {
        c = _nextVideo;
        _nextVideo = null;
        _nextVideoFor = null;
      }
      c ??= await _open(it);
      if (!mounted || !identical(it, _current)) {
        await c?.dispose();
        return;
      }
      if (c == null) {
        setState(() => _videoFailed = true);
        _timed(it.integer('durationMs', 5000));
      } else {
        _video = c;
        c.addListener(_onVideo);
        await c.setVolume(storyMuted.value ? 0 : 1);
        if (!mounted || _video != c) return;
        final ms = c.value.duration.inMilliseconds.clamp(1000, 60000);
        _progress.duration = Duration(milliseconds: ms);
        if (widget.active && !_held) {
          await c.play();
          if (!mounted || _video != c || !widget.active || _held) return;
          _progress.forward(from: 0);
        }
        setState(() {});
      }
    } else {
      setState(() {});
      _timed(it.integer('durationMs', 5000));
    }
    _preloadNext();
  }

  void _timed(int ms) {
    _progress.duration = Duration(milliseconds: ms.clamp(2000, 60000));
    if (widget.active && !_held) _progress.forward(from: 0);
  }

  Future<VideoPlayerController?> _open(Json it) async {
    final m = it.obj('media') ?? const <String, dynamic>{};
    for (final uri in videoSources(m)) {
      if (!mounted) return null;
      final c = clipPlayer(uri);
      try {
        await c.initialize().timeout(const Duration(seconds: 6));
        return c;
      } catch (_) {
        await c.dispose();
      }
    }
    return null;
  }

  /// One item ahead only: warm the next image, or initialise the next video.
  void _preloadNext() {
    final n = _item + 1;
    if (n >= _items.length) return;
    final next = _items[n];
    if (_isVideo(next)) {
      if (_nextVideoFor == n) return;
      _nextVideoFor = n;
      final prev = _nextVideo;
      _nextVideo = null;
      unawaited(prev?.dispose());
      _open(next).then((c) {
        if (!mounted || _nextVideoFor != n) {
          c?.dispose();
          return;
        }
        _nextVideo = c;
      });
    } else {
      // Same URL and decode size SwImage will ask for (full-bleed), so the next tap paints from cache.
      final m = next.obj('media');
      final w = MediaQuery.sizeOf(context).width * MediaQuery.devicePixelRatioOf(context);
      final url = m == null ? null : stillUrl(m, w);
      if (url != null && url.isNotEmpty) precacheImage(ResizeImage.resizeIfNeeded(w.round(), null, swImageProvider(url)), context).ignore();
    }
  }

  void _onVideo() {
    final v = _video?.value;
    if (v == null || !mounted) return;
    if (v.hasError && !_videoFailed) {
      setState(() => _videoFailed = true);
      _timed(3000);
      return;
    }
    // Progress follows playback: hold while buffering.
    if (widget.active && !_held) {
      if (v.isBuffering && _progress.isAnimating) {
        _progress.stop();
        setState(() {});
      } else if (!v.isBuffering && v.isPlaying && !_progress.isAnimating && _progress.value < 1) {
        _progress.forward();
        setState(() {});
      }
    }
  }

  void _onMute() {
    _video?.setVolume(storyMuted.value ? 0 : 1);
    if (mounted) setState(() {});
  }

  void _next() {
    var n = _item + 1;
    while (n < _items.length && _expired(_items[n])) {
      n++;
    }
    if (n < _items.length) {
      _item = n;
      _play();
    } else {
      widget.onNextGroup();
    }
  }

  void _prev() {
    if (_item > 0) {
      _item--;
      _play();
    } else {
      widget.onPrevGroup();
      if (widget.active) _play(); // first group: restart the item
    }
  }

  void _hold(bool on) {
    setState(() => _held = on);
    if (on) {
      _progress.stop();
      _video?.pause();
    } else if (widget.active) {
      _video?.play();
      _progress.forward();
    }
  }

  Future<void> _shop(List<Json> products) async {
    _hold(true);
    final s = ref.s;
    await showSwSheet<void>(context, title: s('looks.shopThisLook'), builder: (ctx) => Padding(padding: EdgeInsets.only(bottom: SwSpace.s6 + MediaQuery.paddingOf(ctx).bottom), child: ProductRail(items: products)));
    if (mounted) _hold(false);
  }

  @override
  void dispose() {
    storyMuted.removeListener(_onMute);
    _progress.dispose();
    _video?.removeListener(_onVideo);
    _video?.dispose();
    _nextVideo?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const on = SwColors.dark;
    final s = ref.s;
    final st = widget.story;
    final item = _current;
    final source = sourceOf(st);
    final v = _video;
    final playing = v != null && v.value.isInitialized && !_videoFailed;
    final isVideo = _isVideo(item);
    final buffering = isVideo && !_videoFailed && widget.active && (v == null || !v.value.isInitialized || v.value.isBuffering);
    final products = item.list('products');
    final caption = item.strN('caption');
    final permalink = item.strN('permalink');
    final chrome = _held ? 0.0 : 1.0;
    final avatar = st.obj('account')?.obj('avatar') ?? st.obj('cover');
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapUp: (d) => d.localPosition.dx > MediaQuery.sizeOf(context).width / 3 ? _next() : _prev(),
      onLongPressStart: (_) => _hold(true),
      onLongPressEnd: (_) => _hold(false),
      child: Stack(fit: StackFit.expand, children: [
        ColoredBox(color: on.canvas),
        SwImage(item.obj('media'), aspectRatio: null, radius: 0, dark: true),
        if (playing)
          FittedBox(fit: BoxFit.cover, clipBehavior: Clip.hardEdge, child: SizedBox(width: v.value.size.width, height: v.value.size.height, child: VideoPlayer(v))),
        IgnorePointer(
          child: DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [on.canvas.withValues(alpha: 0.5), on.canvas.withValues(alpha: 0), on.canvas.withValues(alpha: 0), on.canvas.withValues(alpha: 0.7)], stops: const [0, 0.2, 0.6, 1]))),
        ),
        SafeArea(
          child: AnimatedOpacity(
            opacity: chrome,
            duration: SwMotion.fast,
            child: Padding(
              padding: const EdgeInsets.all(SwSpace.s4),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                // Progress: white on a 30% track; the active segment carries a 1 dp underline in the source colour.
                Row(children: [
                  for (var i = 0; i < _items.length; i++)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 2),
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                          Container(
                            height: 2,
                            color: on.ink.withValues(alpha: 0.3),
                            alignment: Alignment.centerLeft,
                            child: AnimatedBuilder(
                              animation: _progress,
                              builder: (_, _) => FractionallySizedBox(widthFactor: i < _item ? 1 : i == _item ? _progress.value : 0, child: Container(color: on.ink)),
                            ),
                          ),
                          SizedBox(height: 1, child: i == _item ? ColoredBox(color: source.solid(context.sw), child: const SizedBox.expand()) : null),
                        ]),
                      ),
                    ),
                ]),
                const SizedBox(height: SwSpace.s3),
                Row(children: [
                  SizedBox.square(
                    dimension: 34,
                    child: source == SocialSource.editorial
                        ? ClipOval(child: SwImage(avatar, aspectRatio: 1, radius: 0, dark: true))
                        : SourceRing(source: source, seen: false, width: 1.5, gap: 1.5, child: ClipOval(child: SwImage(avatar, aspectRatio: 1, radius: 0, dark: true))),
                  ),
                  const SizedBox(width: SwSpace.s2),
                  Flexible(
                    child: Text(
                      source == SocialSource.editorial ? caps(st.str('title')) : storyLabel(s, st),
                      style: (source == SocialSource.editorial ? context.type.label : context.type.titleS).copyWith(color: on.ink),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (source != SocialSource.editorial) ...[
                    const SizedBox(width: SwSpace.s1),
                    SourceBadge(source, size: 14, border: false),
                  ],
                  if (socialAgo(s, item.strN('postedAt')).isNotEmpty) ...[
                    const SizedBox(width: SwSpace.s2),
                    Text(socialAgo(s, item.strN('postedAt')), style: context.type.caption.copyWith(color: on.ink.withValues(alpha: 0.75))),
                  ],
                  if (buffering) ...[const SizedBox(width: SwSpace.s2), const ALoader(size: ALoaderSize.xs)],
                  const Spacer(),
                  if (isVideo && playing)
                    ValueListenableBuilder<bool>(
                      valueListenable: storyMuted,
                      builder: (context, muted, _) => SwIconButton(icon: muted ? Ic.volumeX : Ic.volume2, color: on.ink, semanticLabel: muted ? s('looks.unmute') : s('looks.mute'), onPressed: () => storyMuted.value = !muted),
                    ),
                  SwIconButton(icon: Ic.x, color: on.ink, semanticLabel: s('common.close'), onPressed: widget.onClose),
                ]),
                const Spacer(),
                if (caption != null)
                  source == SocialSource.editorial
                      ? Text(caption, style: context.type.displayM.copyWith(color: on.ink))
                      : SocialCaption(caption, style: context.type.bodyM.copyWith(color: on.ink), dim: on.muted),
                if (products.isNotEmpty || permalink != null) ...[
                  const SizedBox(height: SwSpace.s4),
                  Row(children: [
                    if (products.isNotEmpty)
                      PressableLink(
                        semanticLabel: s('social.shopCount', {'count': products.length}),
                        loaderOverlay: false,
                        onTap: () => _shop(products),
                        child: FrostedPill(
                          padding: const EdgeInsets.symmetric(horizontal: SwSpace.s4, vertical: SwSpace.s2),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Icon(Ic.shoppingBag, size: 16, color: on.ink),
                            const SizedBox(width: SwSpace.s2),
                            Text(s('social.shopCount', {'count': products.length})),
                          ]),
                        ),
                      ),
                    const Spacer(),
                    if (permalink != null)
                      PressableLink(
                        semanticLabel: s(source.viewOnKey()),
                        loaderOverlay: false,
                        onTap: () async {
                          _hold(true);
                          await openPermalink(permalink);
                          if (mounted) _hold(false);
                        },
                        child: FrostedPill(
                          padding: const EdgeInsets.symmetric(horizontal: SwSpace.s3, vertical: SwSpace.s2),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Text(s(source.viewOnKey())),
                            const SizedBox(width: SwSpace.s1),
                            Icon(Ic.externalLink, size: 14, color: on.ink),
                          ]),
                        ),
                      ),
                  ]),
                ],
                if (item.obj('link') != null) ...[
                  const SizedBox(height: SwSpace.s5),
                  SwButton(
                    label: s('common.seeMore'),
                    icon: Ic.arrowRight,
                    variant: SwButtonVariant.premium,
                    onPressed: () async {
                      _progress.stop();
                      final link = item.obj('link');
                      final root = GoRouter.of(context);
                      widget.onClose();
                      if (link?.str('type') == 'collection') await root.push('/collection/${link!.str('slug', link.str('id'))}');
                    },
                  ),
                ],
                const SizedBox(height: SwSpace.s4),
              ]),
            ),
          ),
        ),
      ]),
    );
  }
}
