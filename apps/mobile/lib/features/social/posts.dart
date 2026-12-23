import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:video_player/video_player.dart';

import 'package:roj_flutter/brand/a_loader.dart';
import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/design/theme.dart';
import 'package:roj_flutter/l10n/strings.dart';
import 'package:roj_flutter/ui/kit.dart';
import '../../ui/social.dart';
import '../shared/video_sources.dart';
import '../home/home_screen.dart' show ProductRail;

/// One post (viewer + deep link). Seeded from the card so the viewer paints instantly.
final postProvider = FutureProvider.autoDispose.family<Json, String>((ref, id) => ref.read(apiProvider).get<Json>('/social/posts/$id'));

/// Cards already on screen, by id: the viewer renders from these while `/social/posts/<id>` loads.
final Map<String, Json> _postSeed = {};

String _heroTag(String id) => 'post-$id';

Future<void> openPost(BuildContext context, Json post) async {
  _postSeed[post.str('id')] = post;
  await context.push('/post/${post.str('id')}');
}

/* ================================================================== Home section */

/// Home posts rail (Instagram + Facebook): no heading — each card is framed in its source's colours, like the story
/// rings, so where it came from reads at a glance. A snapping rail of 78%-wide cards (max 340 dp) so the next one
/// peeks in; the last tile opens every post.
class PostsRailSection extends ConsumerWidget {
  const PostsRailSection({super.key, required this.section});
  final Json section;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final items = section.list('items');
    if (items.isEmpty) return const SizedBox.shrink();
    return Semantics(
      container: true,
      label: ref.s('social.posts.title'),
      child: Padding(
        padding: const EdgeInsets.only(top: SwSpace.s6),
        child: PostsRail(items: items, showCaption: section['showCaption'] != false, viewAll: true),
      ),
    );
  }
}

/// End of the rail: both source badges and "View all posts".
class _ViewAllTile extends ConsumerWidget {
  const _ViewAllTile({required this.width});
  final double width;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.sw;
    final label = ref.s('social.viewAllPosts');
    return SizedBox(
      width: width,
      child: Align(
        alignment: Alignment.topCenter,
        child: PressableLink(
          semanticLabel: label,
          onTap: () => context.push('/posts'),
          child: AspectRatio(
            aspectRatio: 4 / 5,
            child: DecoratedBox(
              decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(SwRadius.md), border: Border.all(color: c.hairline)),
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                const SizedBox(
                  width: 46,
                  height: 26,
                  child: Stack(children: [
                    Positioned(left: 0, child: SourceBadge(SocialSource.instagram, size: 26)),
                    Positioned(right: 0, child: SourceBadge(SocialSource.facebook, size: 26)),
                  ]),
                ),
                const SizedBox(height: SwSpace.s3),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: SwSpace.s3),
                  child: Text(caps(label), textAlign: TextAlign.center, style: context.type.labelS.copyWith(color: c.ink)),
                ),
                const SizedBox(height: SwSpace.s2),
                Icon(Ic.arrowRight, size: 18, color: c.ink),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

class PostsRail extends StatefulWidget {
  const PostsRail({super.key, required this.items, this.showCaption = true, this.viewAll = false});
  final List<Json> items;
  final bool showCaption;
  final bool viewAll;

  /// Card width: 78% of the screen, at most 340 dp.
  static double cardWidth(BuildContext context) => math.min(MediaQuery.sizeOf(context).width * 0.78, 340);

  @override
  State<PostsRail> createState() => _PostsRailState();
}

class _PostsRailState extends State<PostsRail> {
  final _scroll = ScrollController();
  int _focused = 0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
  }

  void _onScroll() {
    final w = PostsRail.cardWidth(context) + SwSpace.s3;
    final i = (_scroll.offset / w).round().clamp(0, widget.items.length - 1); // the "View all" tile never takes focus
    if (i != _focused) setState(() => _focused = i);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final w = PostsRail.cardWidth(context);
    return SizedBox(
      height: postCardExtent(context, w, widget.showCaption),
      child: ListView.separated(
        controller: _scroll,
        scrollDirection: Axis.horizontal,
        physics: _SnapPhysics(itemExtent: w + SwSpace.s3),
        padding: const EdgeInsets.symmetric(horizontal: SwSpace.s5),
        itemCount: widget.items.length + (widget.viewAll ? 1 : 0),
        separatorBuilder: (_, _) => const SizedBox(width: SwSpace.s3),
        itemBuilder: (context, i) => i == widget.items.length
            ? _ViewAllTile(width: math.min(w * 0.5, 160))
            : Reveal(
                index: i,
                animate: i < 3,
                child: PostCard(post: widget.items[i], width: w, showCaption: widget.showCaption, focused: i == _focused),
              ),
      ),
    );
  }
}

/// Height of a post card: 4:5 image + caption (2 lines) + meta row, scaled with the text size.
double postCardExtent(BuildContext context, double width, bool caption) {
  final ts = MediaQuery.textScalerOf(context);
  final text = caption ? ts.scale(SwTextSpecs.bodyS.lineHeight) * 2 + SwSpace.s2 : 0.0;
  return width * 5 / 4 + SwSpace.s3 + text + ts.scale(SwTextSpecs.caption.lineHeight) + SwSpace.s3 + 8;
}

/// Snaps the rail one card at a time (like PageScrollPhysics, but for a padded list with peeking cards).
class _SnapPhysics extends ScrollPhysics {
  const _SnapPhysics({required this.itemExtent, super.parent});
  final double itemExtent;

  @override
  _SnapPhysics applyTo(ScrollPhysics? ancestor) => _SnapPhysics(itemExtent: itemExtent, parent: buildParent(ancestor));

  double _target(ScrollMetrics p, double velocity) {
    var page = p.pixels / itemExtent;
    if (velocity < -tolerance.velocity) {
      page -= 0.5;
    } else if (velocity > tolerance.velocity) {
      page += 0.5;
    }
    return (page.roundToDouble() * itemExtent).clamp(p.minScrollExtent, p.maxScrollExtent);
  }

  @override
  Simulation? createBallisticSimulation(ScrollMetrics position, double velocity) {
    if ((velocity <= 0 && position.pixels <= position.minScrollExtent) || (velocity >= 0 && position.pixels >= position.maxScrollExtent)) {
      return super.createBallisticSimulation(position, velocity);
    }
    final target = _target(position, velocity);
    if (target != position.pixels) return ScrollSpringSimulation(spring, position.pixels, target, velocity, tolerance: toleranceFor(position));
    return null;
  }

  @override
  bool get allowImplicitScrolling => false;
}

class PostCard extends ConsumerStatefulWidget {
  const PostCard({super.key, required this.post, required this.width, this.showCaption = true, this.focused = false});
  final Json post;
  final double width;
  final bool showCaption;
  final bool focused;

  @override
  ConsumerState<PostCard> createState() => _PostCardState();
}

class _PostCardState extends ConsumerState<PostCard> {
  final _idle = IdleOnce();
  Timer? _hintOff;
  bool _hint = false;

  List<Json> get _slides => widget.post.list('slides');

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _maybeHint();
  }

  @override
  void didUpdateWidget(PostCard old) {
    super.didUpdateWidget(old);
    if (old.focused != widget.focused) _maybeHint();
  }

  /// One-shot carousel hint: idle and in focus for 2.5 s → cross-fade to slide 2 and back. Off with Reduce Motion.
  void _maybeHint() {
    if (_slides.length < 2 || context.reduceMotion) return;
    if (!widget.focused) return _idle.cancel();
    _idle.schedule(const Duration(milliseconds: 2500), () {
      if (!mounted) return;
      setState(() => _hint = true);
      // A cancellable timer (not Future.delayed): a card disposed mid-hint (drawer opened, page left) stops it.
      _hintOff = Timer(const Duration(milliseconds: 1400), () {
        if (mounted) setState(() => _hint = false);
      });
    });
  }

  @override
  void dispose() {
    _idle.cancel();
    _hintOff?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.s;
    final c = context.sw;
    final p = widget.post;
    final slides = _slides;
    final count = p.integer('slideCount', slides.length);
    final products = p.list('products');
    final caption = p.strN('caption');
    final ago = socialAgo(s, p.strN('postedAt'));
    final source = sourceOf(p);
    return SizedBox(
      width: widget.width,
      child: PressableLink(
        semanticLabel: [if (count > 1) s('social.carousel', {'count': count}), ?caption].join('. '),
        onPressDown: () => ref.read(postProvider(p.str('id')).future).ignore(),
        onTap: () => openPost(context, p),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Stack(children: [
            // The source's colours frame the photo (2 dp, like a story ring).
            DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(SwRadius.md + 2),
                gradient: source == SocialSource.editorial ? null : LinearGradient(begin: Alignment.bottomLeft, end: Alignment.topRight, colors: source.ring(c)),
                color: source == SocialSource.editorial ? c.hairline : null,
              ),
              child: Padding(
                padding: const EdgeInsets.all(2),
                child: Hero(
              tag: _heroTag(p.str('id')),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(SwRadius.md),
                child: AspectRatio(
                  aspectRatio: 4 / 5,
                  child: Stack(fit: StackFit.expand, children: [
                    SwImage(slides.isEmpty ? null : slides.first, aspectRatio: null, radius: 0),
                    if (slides.length > 1)
                      AnimatedOpacity(
                        opacity: _hint ? 1 : 0,
                        duration: const Duration(milliseconds: 450),
                        curve: SwMotion.atelier,
                        child: SwImage(slides[1], aspectRatio: null, radius: 0),
                      ),
                  ]),
                ),
              ),
            ),
              ),
            ),
            if (count > 1)
              Positioned(
                left: SwSpace.s2 + 2,
                top: SwSpace.s2 + 2,
                child: FrostedPill(child: Text(s('social.slideOf', {'index': _hint ? 2 : 1, 'count': count}))),
              ),
            Positioned(right: SwSpace.s2 + 2, top: SwSpace.s2 + 2, child: SourceBadge(source)),
          ]),
          const SizedBox(height: SwSpace.s3),
          if (widget.showCaption) ...[
            SizedBox(
              width: double.infinity,
              child: SocialCaption(caption ?? '', maxLines: 2, expandable: false, style: context.type.bodyS.copyWith(color: c.ink), dim: c.muted),
            ),
            const SizedBox(height: SwSpace.s2),
          ],
          Row(children: [
            Text(ago, style: context.type.caption.copyWith(color: c.muted)),
            const Spacer(),
            if (products.isNotEmpty)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: SwSpace.s2, vertical: 2),
                decoration: BoxDecoration(border: Border.all(color: c.accent), borderRadius: BorderRadius.circular(SwRadius.full)),
                child: Text(s('social.shop', {'count': products.length}), style: context.type.labelS.copyWith(color: c.ink)),
              ),
          ]),
        ]),
      ),
    );
  }
}

/// Two card skeletons matching [PostCard].
class PostsRailSkeleton extends StatelessWidget {
  const PostsRailSkeleton({super.key});
  @override
  Widget build(BuildContext context) {
    final w = PostsRail.cardWidth(context);
    return SizedBox(
      height: postCardExtent(context, w, true),
      child: ListView(scrollDirection: Axis.horizontal, physics: const NeverScrollableScrollPhysics(), padding: const EdgeInsets.symmetric(horizontal: SwSpace.s5), children: [
        for (var i = 0; i < 2; i++)
          Padding(
            padding: const EdgeInsets.only(right: SwSpace.s3),
            child: SizedBox(
              width: w,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SkeletonBox(aspectRatio: 4 / 5, radius: SwRadius.md),
                const SizedBox(height: SwSpace.s3),
                const SkeletonLine(),
                const SizedBox(height: SwSpace.s2),
                SkeletonLine(width: w * 0.6),
              ]),
            ),
          ),
      ]),
    );
  }
}

/* ================================================================== post viewer */

class PostScreen extends ConsumerWidget {
  const PostScreen({super.key, required this.id});
  final String id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(postProvider(id));
    final post = async.value ?? _postSeed[id];
    final s = ref.s;
    final c = context.sw;
    if (post == null) {
      return Scaffold(
        appBar: AppBar(leading: const _Back()),
        body: async.hasError
            ? (async.error is ApiException && (async.error! as ApiException).status == 404
                ? EmptyState(icon: Ic.image, title: s('social.post.notFound'))
                : LoadError(error: async.error!, onRetry: () => ref.invalidate(postProvider(id))))
            : const Center(child: ALoader(size: ALoaderSize.md)),
      );
    }
    final account = post.obj('account');
    final handle = account?.strN('handle');
    final source = sourceOf(post);
    final permalink = post.strN('permalink');
    final products = post.list('products');
    final more = post.list('more');
    return Scaffold(
      body: GestureDetector(
        onVerticalDragEnd: (d) => (d.primaryVelocity ?? 0) > 600 ? context.pop() : null,
        child: CustomScrollView(slivers: [
          SliverAppBar(
            pinned: true,
            titleSpacing: 0,
            leading: const _Back(),
            centerTitle: false,
            title: Row(children: [
              SourceBadge(source, size: 18, border: false),
              const SizedBox(width: SwSpace.s2),
              Flexible(
                child: Text(
                  source == SocialSource.facebook ? (account?.strN('name') ?? s('social.facebook')) : (handle != null ? '@$handle' : s('social.instagram')),
                  style: context.type.titleS,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: SwSpace.s2),
              Text(socialAgo(s, post.strN('postedAt')), style: context.type.caption.copyWith(color: c.muted)),
            ]),
            actions: [
              if (permalink != null)
                PressableLink(
                  semanticLabel: s(source.viewOnKey()),
                  loaderOverlay: false,
                  onTap: () => openPermalink(permalink),
                  child: Padding(padding: const EdgeInsets.symmetric(horizontal: SwSpace.s4, vertical: SwSpace.s3), child: Text(s(source.viewOnKey()), style: context.type.labelS.copyWith(color: c.ink, decoration: TextDecoration.underline, decorationColor: c.accent))),
                ),
            ],
          ),
          SliverToBoxAdapter(child: _Slides(post: post)),
          if (post.strN('caption') != null)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s5, SwSpace.s5, 0),
                child: SocialCaption(post.str('caption'), maxLines: 4, style: context.type.bodyM.copyWith(color: c.ink), dim: c.muted),
              ),
            ),
          if (products.isNotEmpty) ...[
            SliverToBoxAdapter(child: SectionHeader(s('social.inThisPost'), padding: const EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s8, SwSpace.s5, SwSpace.s4))),
            SliverToBoxAdapter(child: ProductRail(items: products)),
          ],
          if (more.isNotEmpty) ...[
            SliverToBoxAdapter(child: SectionHeader(s('social.moreFromSocial'), onViewAll: () => context.push('/posts'), padding: const EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s8, SwSpace.s5, SwSpace.s4))),
            SliverPadding(padding: const EdgeInsets.symmetric(horizontal: SwSpace.s5), sliver: PostsGridSliver(items: more, replace: true)),
          ],
          SliverToBoxAdapter(child: SizedBox(height: SwSpace.s10 + context.safe.bottom)),
        ]),
      ),
    );
  }
}

class _Slides extends StatefulWidget {
  const _Slides({required this.post});
  final Json post;
  @override
  State<_Slides> createState() => _SlidesState();
}

class _SlidesState extends State<_Slides> {
  final _page = PageController();
  int _index = 0;

  @override
  void dispose() {
    _page.dispose();
    super.dispose();
  }

  /// Native aspect, capped between 4:5 (tallest) and 1:1 (widest); the first slide sets the frame.
  double _ratio(List<Json> slides) {
    if (slides.isEmpty) return 4 / 5;
    final m = slides.first;
    final w = m.dbl('width'), h = m.dbl('height');
    if (w <= 0 || h <= 0) return 4 / 5;
    return (w / h).clamp(4 / 5, 1.0);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.s;
    final c = context.sw;
    final slides = widget.post.list('slides');
    final id = widget.post.str('id');
    return Column(children: [
      Hero(
        tag: _heroTag(id),
        child: AspectRatio(
          aspectRatio: _ratio(slides),
          child: PageView.builder(
            controller: _page,
            itemCount: math.max(1, slides.length),
            onPageChanged: (i) => setState(() => _index = i),
            itemBuilder: (context, i) {
              final m = slides.isEmpty ? null : slides[i];
              return Semantics(
                label: slides.length > 1 ? s('social.slides', {'index': i + 1, 'count': slides.length}) : null,
                child: m != null && m.str('type') == 'VIDEO' ? _VideoSlide(media: m, active: i == _index) : _ZoomSlide(media: m),
              );
            },
          ),
        ),
      ),
      if (slides.length > 1)
        Padding(
          padding: const EdgeInsets.only(top: SwSpace.s3),
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            for (var i = 0; i < slides.length; i++)
              AnimatedContainer(
                duration: context.reduceMotion ? Duration.zero : SwMotion.fast,
                margin: const EdgeInsets.symmetric(horizontal: 3),
                width: 6,
                height: 6,
                decoration: BoxDecoration(shape: BoxShape.circle, color: i == _index ? c.ink : c.hairline),
              ),
          ]),
        ),
    ]);
  }
}

/// Pinch and double-tap zoom; springs back on release.
class _ZoomSlide extends StatefulWidget {
  const _ZoomSlide({required this.media});
  final Json? media;
  @override
  State<_ZoomSlide> createState() => _ZoomSlideState();
}

class _ZoomSlideState extends State<_ZoomSlide> with SingleTickerProviderStateMixin {
  final _tc = TransformationController();
  late final AnimationController _anim = AnimationController(vsync: this, duration: SwMotion.base);
  Animation<Matrix4>? _a;
  TapDownDetails? _tap;

  @override
  void initState() {
    super.initState();
    _anim.addListener(() {
      if (_a != null) _tc.value = _a!.value;
    });
  }

  void _animateTo(Matrix4 m) {
    if (context.reduceMotion) {
      _tc.value = m;
      return;
    }
    _a = Matrix4Tween(begin: _tc.value, end: m).animate(CurvedAnimation(parent: _anim, curve: SwMotion.atelier));
    _anim.forward(from: 0);
  }

  @override
  void dispose() {
    _anim.dispose();
    _tc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onDoubleTapDown: (d) => _tap = d,
      onDoubleTap: () {
        if (_tc.value.getMaxScaleOnAxis() > 1.01) return _animateTo(Matrix4.identity());
        final p = _tap?.localPosition ?? Offset.zero;
        _animateTo(Matrix4.identity()
          ..translateByDouble(-p.dx, -p.dy, 0, 1)
          ..scaleByDouble(2.0, 2.0, 1, 1));
      },
      child: InteractiveViewer(
        transformationController: _tc,
        minScale: 1,
        maxScale: 4,
        clipBehavior: Clip.hardEdge,
        child: SwImage(widget.media, aspectRatio: null, radius: 0),
      ),
    );
  }
}

/// Video slide: muted autoplay while visible, tap toggles sound.
class _VideoSlide extends StatefulWidget {
  const _VideoSlide({required this.media, required this.active});
  final Json media;
  final bool active;
  @override
  State<_VideoSlide> createState() => _VideoSlideState();
}

class _VideoSlideState extends State<_VideoSlide> {
  VideoPlayerController? _c;
  bool _muted = true;

  @override
  void initState() {
    super.initState();
    _open();
  }

  Future<void> _open() async {
    for (final uri in videoSources(widget.media)) {
      if (!mounted) return;
      final c = clipPlayer(uri);
      _c = c;
      try {
        await c.initialize().timeout(const Duration(seconds: 6));
        if (!mounted) return;
        await c.setVolume(_muted ? 0 : 1);
        if (!mounted) return;
        await c.setLooping(true);
        if (!mounted) return;
        if (widget.active) await c.play();
        if (mounted) setState(() {});
        return;
      } catch (_) {
        if (!mounted) return;
        _c = null;
        await c.dispose();
      }
    }
  }

  @override
  void didUpdateWidget(_VideoSlide old) {
    super.didUpdateWidget(old);
    final c = _c;
    if (c == null || !c.value.isInitialized) return;
    widget.active ? c.play() : c.pause();
  }

  @override
  void dispose() {
    _c?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _c;
    final ready = c != null && c.value.isInitialized;
    const on = SwColors.dark;
    return GestureDetector(
      onTap: () {
        setState(() => _muted = !_muted);
        c?.setVolume(_muted ? 0 : 1);
      },
      child: Stack(fit: StackFit.expand, children: [
        SwImage(widget.media, aspectRatio: null, radius: 0),
        if (ready) FittedBox(fit: BoxFit.cover, clipBehavior: Clip.hardEdge, child: SizedBox(width: c.value.size.width, height: c.value.size.height, child: VideoPlayer(c))),
        Positioned(
          right: SwSpace.s3,
          bottom: SwSpace.s3,
          child: FrostedPill(padding: const EdgeInsets.all(SwSpace.s2), child: Icon(_muted ? Ic.volumeX : Ic.volume2, size: 16, color: on.ink, semanticLabel: _muted ? context.s('looks.unmute') : context.s('looks.mute'))),
        ),
      ]),
    );
  }
}

/* ================================================================== posts grid (View all) */

class PostsGridSliver extends ConsumerWidget {
  const PostsGridSliver({super.key, required this.items, this.replace = false});
  final List<Json> items;

  /// From inside a post viewer: replace the route instead of stacking viewers.
  final bool replace;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.s;
    return SliverGrid.builder(
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 3, crossAxisSpacing: 2, mainAxisSpacing: 2),
      itemCount: items.length,
      itemBuilder: (context, i) {
        final p = items[i];
        final slides = p.list('slides');
        final count = p.integer('slideCount', slides.length);
        return PressableLink(
          semanticLabel: [if (count > 1) s('social.carousel', {'count': count}), p.str('caption')].join('. '),
          onPressDown: () => ref.read(postProvider(p.str('id')).future).ignore(),
          onTap: () async {
            _postSeed[p.str('id')] = p;
            replace ? context.pushReplacement('/post/${p.str('id')}') : await context.push('/post/${p.str('id')}');
          },
          child: Stack(fit: StackFit.expand, children: [
            SwImage(slides.isEmpty ? null : slides.first, aspectRatio: 1, radius: 0),
            if (count > 1) Positioned(right: SwSpace.s2, top: SwSpace.s2, child: Icon(Ic.copy, size: 16, color: SwColors.dark.ink, shadows: [Shadow(blurRadius: 4, color: SwColors.dark.canvas.withValues(alpha: 0.5))])),
          ]),
        );
      },
    );
  }
}

class PostsScreen extends ConsumerStatefulWidget {
  const PostsScreen({super.key});
  @override
  ConsumerState<PostsScreen> createState() => _PostsScreenState();
}

class _PostsScreenState extends ConsumerState<PostsScreen> {
  final List<Json> _items = [];
  Json? _account;
  String? _cursor;
  bool _loading = false;
  bool _done = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool reset = false}) async {
    if (_loading || (_done && !reset)) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await ref.read(apiProvider).get<Json>('/social/posts', query: {if (!reset && _cursor != null) 'cursor': _cursor});
      if (!mounted) return;
      setState(() {
        if (reset) _items.clear();
        _items.addAll(r.list('items'));
        _account = r.obj('account') ?? _account;
        _cursor = r.strN('nextCursor');
        _done = _cursor == null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// The sources among the loaded posts (Instagram when none are loaded yet), for the title badges.
  List<SocialSource> get _sources {
    final found = {for (final p in _items) sourceOf(p)}..remove(SocialSource.editorial);
    return found.isEmpty ? const [SocialSource.instagram] : found.toList();
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.s;
    final c = context.sw;
    return Scaffold(
      appBar: AppBar(
        leading: const _Back(),
        title: Row(mainAxisSize: MainAxisSize.min, children: [
          for (final src in _sources) Padding(padding: const EdgeInsets.only(right: 2), child: SourceBadge(src, size: 18)),
          const SizedBox(width: SwSpace.s2),
          Flexible(child: Text(s('social.posts.title'), maxLines: 1, overflow: TextOverflow.ellipsis)),
        ]),
      ),
      body: NotificationListener<ScrollNotification>(
        onNotification: (n) {
          if (n.metrics.extentAfter < 600) _load();
          return false;
        },
        child: SwRefresh(
          onRefresh: () => _load(reset: true),
          child: CustomScrollView(slivers: [
            if (_items.isEmpty && _loading)
              SliverGrid.builder(
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 3, crossAxisSpacing: 2, mainAxisSpacing: 2),
                itemCount: 12,
                itemBuilder: (_, _) => const SkeletonBox(radius: 0),
              )
            else if (_items.isEmpty && _error != null)
              SliverFillRemaining(child: LoadError(error: _error!, onRetry: () => _load(reset: true)))
            else if (_items.isEmpty)
              SliverFillRemaining(child: EmptyState(icon: Ic.image, title: s('social.posts.empty')))
            else
              PostsGridSliver(items: _items),
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(0, SwSpace.s6, 0, SwSpace.s6 + context.safe.bottom),
                child: Center(child: _loading && _items.isNotEmpty ? const ALoader(size: ALoaderSize.sm) : (_error != null && _items.isNotEmpty ? TextButton(onPressed: _load, child: Text(s('common.retry'), style: context.type.label.copyWith(color: c.ink))) : const SizedBox.shrink())),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Back, or Home when the page was opened from a deep link with nothing underneath.
class _Back extends StatelessWidget {
  const _Back();
  @override
  Widget build(BuildContext context) => SwIconButton(
        icon: Ic.arrowLeft,
        semanticLabel: context.s('common.back'),
        onPressed: () => context.canPop() ? context.pop() : context.go('/'),
      );
}
