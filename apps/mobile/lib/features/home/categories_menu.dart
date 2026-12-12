import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:roj_flutter/core/funnel.dart';
import 'package:go_router/go_router.dart';

import 'package:roj_flutter/brand/a_loader.dart';
import 'package:roj_flutter/brand/roomofjeans.g.dart';
import 'package:roj_flutter/core/api.dart';
import '../../state/providers.dart';
import 'package:roj_flutter/design/theme.dart';
import 'package:roj_flutter/l10n/strings.dart';
import 'package:roj_flutter/ui/kit.dart';
import '../shared/nav.dart';
import 'category_bar.dart';

const _prefHint = 'sw.categoriesHintSeen';
const _prefOpened = 'sw.categoriesOpened';
const _prefSessions = 'sw.categoriesSessions';

/// Home sessions counted once per launch: the one-time hint waits until two have passed without the menu opening.
bool _sessionCounted = false;

/// Nudges shown this app session (the hanger swings at most [_maxNudges] times per launch).
int _nudgesThisSession = 0;
const _maxNudges = 3;

@visibleForTesting
void resetCategoriesNudge() {
  _nudgesThisSession = 0;
  _sessionCounted = false;
}

/* ------------------------------------------------------------------ data */

/// One row of the menu: a category (its nav subtree nested) or a quick link (`new_in`, `sale`, `all_categories`).
class MenuEntry {
  const MenuEntry.category(Json this.category) : link = null;
  const MenuEntry.link(String this.link) : category = null;
  final Json? category;
  final String? link;
  String get id => category?.str('id') ?? 'link:$link';
  bool get hasChildren => category?.flag('hasChildren') ?? false;
}

class MenuGroup {
  const MenuGroup(this.entries, {this.label});
  final String? label;
  final List<MenuEntry> entries;
}

/// The menu as configured: the Home payload's `category_bar` section (`menuGroups`, or its items grouped by
/// default); null when Home has no such section yet.
({List<MenuGroup> groups, List<Json> roots, List<String> quick})? menuFromHome(Json home) {
  final bar = home.list('sections').where((s) => s.str('type') == 'category_bar').firstOrNull;
  if (bar == null) return null;
  final quick = [for (final q in (bar['quickFilters'] as List?) ?? const ['new_in', 'best_sellers', 'sale']) '$q'];
  final groups = bar.list('menuGroups');
  if (groups.isEmpty) return (groups: defaultMenuGroups(bar.list('items')), roots: bar.list('items'), quick: quick);
  return (
    groups: [
      for (final g in groups)
        MenuGroup(label: g.strN('label'), [
          for (final e in g.list('items'))
            if (e.str('kind') == 'link') MenuEntry.link(e.str('key')) else MenuEntry.category(e),
        ]),
    ],
    roots: bar.list('items'),
    quick: quick,
  );
}

const _departments = ['women', 'men', 'kids'];

/// Departments (Women, Men, Kids), the other roots, then the quick links — the API's default.
List<MenuGroup> defaultMenuGroups(List<Json> roots) {
  final dept = [for (final d in _departments) ...roots.where((r) => r.str('slug').toLowerCase() == d)];
  final other = roots.where((r) => !_departments.contains(r.str('slug').toLowerCase())).toList();
  return [
    if (dept.isNotEmpty) MenuGroup([for (final c in dept) MenuEntry.category(c)]),
    if (other.isNotEmpty) MenuGroup([for (final c in other) MenuEntry.category(c)]),
    const MenuGroup([MenuEntry.link('new_in'), MenuEntry.link('sale'), MenuEntry.link('all_categories')]),
  ];
}

/// `/categories` tree → the bar's node shape (empty categories out, pass-through single-child levels skipped).
Json barNode(Json n) {
  List<Json> live(Json x) => [for (final c in x.list('children')) if (!c.containsKey('productCount') || c.integer('productCount') > 0) c];
  var kids = live(n);
  while (kids.length == 1 && live(kids.first).isNotEmpty) {
    kids = live(kids.first);
  }
  final out = [for (final k in kids) barNode(k)];
  return {...n, 'hasChildren': out.isNotEmpty, 'childCount': out.length, 'children': out};
}

/* ------------------------------------------------------------------ the header button */

/// Home header action where the bell used to be: a hanger with "Categories" under it (the tab-bar label style, so
/// header and tab bar read as one system). Opens the floating categories menu; while it is open the hanger morphs to
/// an ink circle with an × and the label reads "Close".
class CategoriesMenuButton extends ConsumerStatefulWidget {
  const CategoriesMenuButton({super.key});
  @override
  ConsumerState<CategoriesMenuButton> createState() => _CategoriesMenuButtonState();
}

class _CategoriesMenuButtonState extends ConsumerState<CategoriesMenuButton> with SingleTickerProviderStateMixin {
  final _key = GlobalKey();
  _MenuRoute? _route;
  bool _waiting = false;
  OverlayEntry? _hint;
  Timer? _hintTimer;

  /// The nudge: the hanger swings from its hook like a hanger knocked on a rail (a damped pendulum), a moving-gold
  /// sweep (the wordmark's ramp) crosses the label and a soft gold halo breathes once. Until the shopper has opened the menu it runs up to 3 times per session
  /// (2.2 s after Home appears, then every 10 s while Home stays in front); afterwards one quiet swing per session.
  /// Reduce Motion: no swing and no sweep, a single opacity pulse of the label. Paused offscreen (TickerMode), cancelled on any tap.
  late final AnimationController _nudge = AnimationController(vsync: this, duration: const Duration(milliseconds: 1500));
  Timer? _nudgeTimer;
  bool _halo = true;
  bool _pressed = false;

  bool get _open => _route != null;

  @override
  void initState() {
    super.initState();
    final prefs = ref.read(prefsProvider);
    var first = const Duration(milliseconds: 2200);
    if (!_sessionCounted) {
      _sessionCounted = true;
      prefs.setInt(_prefSessions, (prefs.getInt(_prefSessions) ?? 0) + 1);
    }
    // The label explains the button now: the tooltip only for someone who still hasn't opened it after 2 sessions.
    final sessions = prefs.getInt(_prefSessions) ?? 1;
    if (prefs.getBool(_prefHint) != true && !_openedBefore && sessions > 2) {
      prefs.setBool(_prefHint, true);
      WidgetsBinding.instance.addPostFrameCallback((_) => _showHint());
      first = const Duration(seconds: 5); // after the one-time hint has had its moment
    }
    _scheduleNudge(first);
  }

  @override
  void dispose() {
    _hideHint();
    _nudgeTimer?.cancel();
    _nudge.dispose();
    super.dispose();
  }

  /* -- nudge */

  bool get _openedBefore => ref.read(prefsProvider).getBool(_prefOpened) == true;

  void _scheduleNudge(Duration after) {
    _nudgeTimer?.cancel();
    final limit = _openedBefore ? 1 : _maxNudges;
    if (_nudgesThisSession >= limit) return;
    _nudgeTimer = Timer(after, _runNudge);
  }

  Future<void> _runNudge() async {
    if (!mounted || _open || _waiting || _hint != null) return _scheduleNudge(const Duration(seconds: 10));
    // Only while Home is the screen in front (not under a pushed page or a sheet).
    if (ModalRoute.of(context)?.isCurrent == false || !TickerMode.valuesOf(context).enabled) return _scheduleNudge(const Duration(seconds: 10));
    _nudgesThisSession++;
    setState(() => _halo = !_openedBefore);
    await _nudge.forward(from: 0).orCancel.catchError((_) {});
    if (mounted) _scheduleNudge(const Duration(seconds: 10));
  }

  void _stopNudge() {
    _nudgeTimer?.cancel();
    if (_nudge.isAnimating) _nudge.value = 0;
  }

  /* -- one-time hint: "Categories are here", 4 s or any tap */

  void _showHint() {
    if (!mounted || _hint != null) return;
    final box = _key.currentContext?.findRenderObject() as RenderBox?;
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (box == null || !box.attached || overlay == null) return;
    final rect = box.localToGlobal(Offset.zero) & box.size;
    final screenW = MediaQuery.sizeOf(context).width;
    _hint = OverlayEntry(
      builder: (_) => _Hint(
        right: screenW - rect.right,
        top: rect.bottom + 4,
        arrowX: rect.width / 2,
        label: ref.s('menu.hint'),
        onDismiss: _hideHint,
      ),
    );
    overlay.insert(_hint!);
    _hintTimer = Timer(const Duration(seconds: 4), _hideHint);
  }

  void _hideHint() {
    _hintTimer?.cancel();
    _hintTimer = null;
    _hint?.remove();
    _hint = null;
  }

  /* -- open / close */

  Future<({List<MenuGroup> groups, List<Json> roots, List<String> quick})?> _data() async {
    final home = ref.read(homeProvider).value;
    final fromHome = home == null ? null : menuFromHome(home);
    if (fromHome != null) return fromHome;
    final cats = ref.read(categoriesProvider).value;
    if (cats != null) return _fromCategories(cats);
    // Neither is ready: the hanger becomes our loader until one arrives.
    setState(() => _waiting = true);
    try {
      final c = Completer<({List<MenuGroup> groups, List<Json> roots, List<String> quick})?>();
      ref.read(homeProvider.future).then((h) {
        final m = menuFromHome(h);
        if (m != null && !c.isCompleted) c.complete(m);
      }).ignore();
      ref.read(categoriesProvider.future).then((x) {
        if (!c.isCompleted) c.complete(_fromCategories(x));
      }, onError: (Object e) {
        if (!c.isCompleted) c.complete(null);
      });
      return await c.future.timeout(const Duration(seconds: 12), onTimeout: () => null);
    } finally {
      if (mounted) setState(() => _waiting = false);
    }
  }

  ({List<MenuGroup> groups, List<Json> roots, List<String> quick}) _fromCategories(List<Json> cats) {
    final roots = [for (final r in cats) if (!r.containsKey('productCount') || r.integer('productCount') > 0) barNode(r)];
    return (groups: defaultMenuGroups(roots), roots: roots, quick: const ['new_in', 'best_sellers', 'sale']);
  }

  Future<void> _toggle() async {
    _hideHint();
    _stopNudge();
    final prefs = ref.read(prefsProvider);
    if (prefs.getBool(_prefOpened) != true) prefs.setBool(_prefOpened, true); // convinced: no more nudging
    if (_open) {
      _close();
      return;
    }
    if (_waiting) return;
    HapticFeedback.selectionClick();
    final data = await _data();
    if (!mounted || data == null || _open) return;
    final box = _key.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    final rect = box.localToGlobal(Offset.zero) & box.size;
    // The header's bottom edge: the button sits centred in the pinned bar (true at every text scale).
    final headerBottom = rect.center.dy + homeHeaderHeight / 2;
    final route = _MenuRoute(
      anchor: rect,
      headerBottom: math.max(headerBottom, rect.bottom),
      groups: data.groups,
      onParent: (c) => _openDrawer(c, data.quick),
      onLeaf: _openLeaf,
      onAll: () => _openAll(data.roots, data.quick),
      label: ref.s('menu.categories'),
    );
    setState(() => _route = route);
    final nav = Navigator.of(context, rootNavigator: true);
    nav.push(route).whenComplete(() {
      if (mounted && _route == route) setState(() => _route = null);
    });
  }

  /// The menu fades out (140 ms) while whatever comes next (drawer, list) rises: one motion, no flash.
  void _close() {
    final r = _route;
    if (r == null) return;
    setState(() => _route = null);
    if (!r.isActive) return;
    if (r.isCurrent) {
      r.navigator?.pop();
    } else {
      r.navigator?.removeRoute(r);
    }
  }

  void _dismissMenu() => _close();

  void _openDrawer(Json c, List<String> quick) {
    _dismissMenu();
    unawaited(showCategoryDrawer(context, ref, c, quickFilters: quick));
  }

  /// The row already showed our loader while the first page was fetched: close and push together.
  void _openLeaf(String slug, String title, Map<String, String> params) {
    _dismissMenu();
    unawaited(context.push(categoryLocation(slug, title, params)));
  }

  void _openAll(List<Json> roots, List<String> quick) {
    _dismissMenu();
    unawaited(showAllCategoriesSheet(context, ref, roots, quickFilters: quick));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    final reduce = context.reduceMotion;
    final s = ref.s;
    final icon = _open
        ? Container(
            key: const ValueKey('close'),
            width: 28,
            height: 28,
            decoration: BoxDecoration(color: c.ink, shape: BoxShape.circle),
            alignment: Alignment.center,
            child: Icon(Ic.x, size: 16, color: c.onInk),
          )
        : SizedBox.square(
            key: const ValueKey('hanger'),
            dimension: 28,
            child: _waiting
                ? const Center(child: ALoader(size: ALoaderSize.xs))
                : AnimatedBuilder(
                    animation: _nudge,
                    builder: (context, _) {
                      final t = _nudge.value;
                      final moving = !reduce && _nudge.isAnimating;
                      return CustomPaint(
                        painter: _HangerPainter(
                          color: c.ink,
                          swing: moving ? _swing(t) : 0,
                          halo: _halo && _nudge.isAnimating ? math.sin(math.pi * t) : 0,
                          haloColor: c.accent,
                        ),
                      );
                    },
                  ),
          );
    return Semantics(
      button: true,
      label: s('menu.categories'),
      expanded: _open,
      excludeSemantics: true,
      child: GestureDetector(
        key: _key,
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: _toggle,
        child: HeaderAction(
          active: _open,
          pressed: _pressed,
          label: _open ? s('header.close') : s('header.categories'),
          labelKey: const ValueKey('categories-label'),
          sweep: _nudge,
          sweepOn: _nudge.isAnimating,
          icon: AnimatedSwitcher(
            duration: reduce ? Duration.zero : const Duration(milliseconds: 160),
            switchInCurve: SwMotion.atelier,
            switchOutCurve: SwMotion.atelier,
            transitionBuilder: (w, a) => FadeTransition(
              opacity: a,
              child: RotationTransition(turns: Tween(begin: w.key == const ValueKey('close') ? -0.125 : 0.125, end: 0.0).animate(a), child: w),
            ),
            child: icon,
          ),
        ),
      ),
    );
  }
}

/// Home header height: tall enough for an icon with its label under it (the tab bar's rhythm).
const double homeHeaderHeight = 60;

/// A labelled header action (Categories, Wishlist): a 28 dp icon box with a short label under it in the tab-bar
/// label style (10.5 sp, w600; ink when [active], muted otherwise; text scale capped at 1.15, never wraps). The
/// hit area is at least 44 × 44. While [sweepOn], the wordmark's moving gold passes once across the label as
/// [sweep] runs 0 → 1 (Reduce Motion: a single opacity pulse instead). [pressed] dips the icon 2 dp with the
/// standard press scale; a label change cross-fades in 120 ms.
class HeaderAction extends StatelessWidget {
  const HeaderAction({super.key, required this.icon, required this.label, this.labelKey, this.active = false, this.pressed = false, this.sweep, this.sweepOn = false});
  final Widget icon;
  final String label;
  final Key? labelKey;
  final bool active;
  final bool pressed;
  final Animation<double>? sweep;
  final bool sweepOn;

  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    final reduce = context.reduceMotion;
    final style = context.type.caption.copyWith(fontSize: 10.5, height: 1.2, letterSpacing: 0.1, color: active ? c.ink : c.muted, fontWeight: FontWeight.w600);
    Widget text = AnimatedSwitcher(
      duration: reduce ? Duration.zero : const Duration(milliseconds: 120),
      layoutBuilder: (cur, prev) => Stack(alignment: Alignment.center, children: [...prev, ?cur]),
      child: Text(label, key: ValueKey(label), style: style, maxLines: 1, softWrap: false, overflow: TextOverflow.fade),
    );
    final sw = sweep;
    if (sw != null) {
      final dark = Theme.of(context).brightness == Brightness.dark;
      final ramp = dark ? RojGold.rampBright : RojGold.rampDeep;
      final base = style.color!;
      text = AnimatedBuilder(
        animation: sw,
        child: text,
        builder: (context, child) {
          final t = sw.value;
          if (!sweepOn || t <= 0 || t >= 1) return child!;
          if (reduce) return Opacity(opacity: 1 - 0.55 * math.sin(math.pi * t), child: child);
          return ShaderMask(
            blendMode: BlendMode.srcIn,
            shaderCallback: (r) {
              // A gold band 1.2 label-widths wide slides from off the left edge to off the right edge.
              final w = r.width * 1.2;
              final x = -w + (r.width + w) * Curves.easeInOut.transform(t);
              return LinearGradient(
                colors: [base, ...ramp, base],
                stops: const [0, .2, .35, .5, .65, .8, 1],
              ).createShader(Rect.fromLTWH(x, 0, w, r.height));
            },
            child: child,
          );
        },
      );
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Column(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center, children: [
          AnimatedContainer(
            duration: reduce ? Duration.zero : SwMotion.instant,
            curve: SwMotion.standard,
            transform: Matrix4.translationValues(0, pressed ? 2 : 0, 0),
            child: AnimatedScale(scale: pressed ? SwMotion.pressScale : 1, duration: reduce ? Duration.zero : SwMotion.instant, child: icon),
          ),
          const SizedBox(height: 2),
          MediaQuery.withClampedTextScaling(maxScaleFactor: 1.15, child: KeyedSubtree(key: labelKey, child: text)),
        ]),
      ),
    );
  }
}

/// Damped pendulum (radians): ±14° falling to rest over the nudge, about two and a half swings.
double _swing(double t) => 0.24 * math.exp(-3.2 * t) * math.sin(2 * math.pi * 2.4 * t);

/// The hanger glyph, drawn at Lucide-300 weight (1.5 on a 24 grid): hook loop on top, then the shoulders, 22 dp
/// (the tab icons' size). [swing] rotates the body about the hook, [halo] (0–1) paints a soft gold disc behind.
class _HangerPainter extends CustomPainter {
  const _HangerPainter({required this.color, this.swing = 0, this.halo = 0, this.haloColor});
  final Color color;
  final double swing;
  final double halo;
  final Color? haloColor;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    if (halo > 0 && haloColor != null) {
      final r = size.width / 2 * (0.62 + 0.38 * halo);
      canvas.drawCircle(size.center(Offset.zero), r, Paint()..color = haloColor!.withValues(alpha: 0.22 * halo));
    }
    const g = 22.0;
    final k = g / 24;
    final o = Offset((size.width - g) / 2, (size.height - g) / 2);
    canvas.save();
    canvas.translate(o.dx, o.dy);
    canvas.scale(k);
    if (swing != 0) {
      // Pivot at the top of the hook, where a hanger hangs from the rail.
      canvas.translate(12, 3);
      canvas.rotate(swing);
      canvas.translate(-12, -3);
    }
    p.strokeWidth = 1.5;
    final hook = Path()
      ..addArc(Rect.fromCircle(center: const Offset(12, 5.5), radius: 2.5), math.pi, math.pi * 1.5)
      ..moveTo(12, 8)
      ..lineTo(12, 9.6);
    canvas.drawPath(hook, p);
    final body = Path()
      ..moveTo(12, 9.6)
      ..lineTo(21.2, 16.1)
      ..quadraticBezierTo(22.6, 17.4, 20.6, 17.6)
      ..lineTo(3.4, 17.6)
      ..quadraticBezierTo(1.4, 17.4, 2.8, 16.1)
      ..close();
    canvas.drawPath(body, p);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_HangerPainter old) => old.color != color || old.swing != swing || old.halo != halo;
}

/// Small ink tooltip under the button with an arrow; any tap anywhere dismisses it (and still goes through).
class _Hint extends StatelessWidget {
  const _Hint({required this.right, required this.top, required this.arrowX, required this.label, required this.onDismiss});
  final double right, top, arrowX;
  final String label;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    return Stack(children: [
      Positioned.fill(child: Listener(behavior: HitTestBehavior.translucent, onPointerDown: (_) => onDismiss())),
      Positioned(
        right: right,
        top: top,
        child: IgnorePointer(
          child: TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: 1),
            duration: context.reduceMotion ? Duration.zero : SwMotion.base,
            curve: SwMotion.atelier,
            builder: (_, v, child) => Opacity(opacity: v, child: Transform.translate(offset: Offset(0, (1 - v) * -4), child: child)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [
              Padding(
                padding: EdgeInsets.only(right: math.max(0, arrowX - 6)),
                child: CustomPaint(size: const Size(12, 6), painter: _ArrowPainter(c.ink)),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: SwSpace.s3, vertical: SwSpace.s2),
                decoration: BoxDecoration(color: c.ink, borderRadius: BorderRadius.circular(SwRadius.sm)),
                child: Text(label, style: context.type.caption.copyWith(color: c.onInk, fontWeight: FontWeight.w600)),
              ),
            ]),
          ),
        ),
      ),
    ]);
  }
}

class _ArrowPainter extends CustomPainter {
  const _ArrowPainter(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) => canvas.drawPath(
        Path()
          ..moveTo(0, size.height)
          ..lineTo(size.width / 2, 0)
          ..lineTo(size.width, size.height)
          ..close(),
        Paint()..color = color,
      );
  @override
  bool shouldRepaint(_ArrowPainter old) => old.color != color;
}

/* ------------------------------------------------------------------ the floating menu */

/// A route without a full-screen barrier: the page under the header dims and closes the menu on tap or drag;
/// the header itself stays undimmed and tappable (its × closes). Android back / Escape pop it.
class _MenuRoute extends PopupRoute<void> {
  _MenuRoute({required this.anchor, required this.headerBottom, required this.groups, required this.onParent, required this.onLeaf, required this.onAll, required this.label});
  final Rect anchor;
  final double headerBottom;
  final List<MenuGroup> groups;
  final void Function(Json) onParent;
  final void Function(String slug, String title, Map<String, String> params) onLeaf;
  final VoidCallback onAll;
  final String label;

  @override
  Color? get barrierColor => null;
  @override
  bool get barrierDismissible => false;
  @override
  String? get barrierLabel => null;
  @override
  Duration get transitionDuration => const Duration(milliseconds: 180);
  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 140);

  @override
  Widget buildModalBarrier() => const SizedBox.shrink();

  @override
  Widget buildPage(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation) => _CategoriesMenu(route: this);
}

class _CategoriesMenu extends ConsumerStatefulWidget {
  const _CategoriesMenu({required this.route});
  final _MenuRoute route;
  @override
  ConsumerState<_CategoriesMenu> createState() => _CategoriesMenuState();
}

class _CategoriesMenuState extends ConsumerState<_CategoriesMenu> with SingleTickerProviderStateMixin {
  late final AnimationController _rows = AnimationController(vsync: this, duration: const Duration(milliseconds: 180 + 15 * 8));
  final _scroll = ScrollController();
  String? _pending; // the row whose loader is showing; the others are disabled
  bool _fade = false;

  @override
  void initState() {
    super.initState();
    trackFunnel(ref, 'categories_menu_opened');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (context.reduceMotion) {
        _rows.value = 1;
      } else {
        _rows.forward();
      }
      // Overflowing from the start: the bottom fade says there is more below.
      if (_scroll.hasClients && _scroll.position.extentAfter > 1) setState(() => _fade = true);
    });
  }

  @override
  void dispose() {
    _rows.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _close() {
    if (widget.route.isCurrent) Navigator.of(context).pop();
  }

  static const _links = {
    'new_in': ('menu.new_in', Ic.sparkles, {'isNew': '1', 'sort': 'newest'}),
    'sale': ('menu.sale', Ic.tag, {'onSale': '1'}),
    'all_categories': ('menu.all_categories', Ic.layoutGrid, <String, String>{}),
  };

  Future<void> _tap(MenuEntry e) async {
    if (_pending != null) return;
    HapticFeedback.selectionClick();
    final cat = e.category;
    if (cat != null && e.hasChildren) {
      widget.route.onParent(cat);
      return;
    }
    if (e.link == 'all_categories') {
      widget.route.onAll();
      return;
    }
    final (slug, title, params) = cat != null ? (cat.str('slug'), cat.str('name'), const <String, String>{}) : ('all', ref.s(_links[e.link]!.$1), _links[e.link]!.$3);
    setState(() => _pending = e.id);
    await prefetchCategory(ref, slug, params: params);
    if (!mounted) return;
    widget.route.onLeaf(slug, title, params);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    final s = ref.s;
    final size = MediaQuery.sizeOf(context);
    final reduce = context.reduceMotion;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final route = widget.route;
    final width = math.min((size.width * 0.74).clamp(260.0, 320.0).toDouble(), size.width - 24);
    final top = route.headerBottom + SwSpace.s2;
    final right = math.max(12.0, size.width - route.anchor.right);
    final a = CurvedAnimation(parent: route.animation!, curve: SwMotion.atelier, reverseCurve: SwMotion.accelerate);

    var index = 0;
    final children = <Widget>[
      Padding(
        padding: const EdgeInsets.fromLTRB(22, SwSpace.s4, 20, SwSpace.s1),
        child: Text(caps(s('menu.shopByCategory')), style: context.type.label.copyWith(color: c.muted)),
      ),
      for (final (gi, g) in route.groups.indexed) ...[
        if (gi > 0) Divider(height: SwSpace.s2 + 1, thickness: 1, color: c.hairline),
        if (g.label != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(22, SwSpace.s2, 20, 0),
            child: Text(caps(g.label!), style: context.type.labelS.copyWith(color: c.muted)),
          ),
        for (final e in g.entries) _stagger(index++, _row(e)),
      ],
      const SizedBox(height: SwSpace.s2),
    ];

    final card = ClipRRect(
      borderRadius: BorderRadius.circular(SwRadius.lg),
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 20, sigmaY: 20),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: c.surface.withValues(alpha: 0.92),
            borderRadius: BorderRadius.circular(SwRadius.lg),
            border: Border.all(color: c.ink.withValues(alpha: 0.05)),
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: _maxHeight(context, size.height * 0.7)),
            child: NotificationListener<ScrollMetricsNotification>(
              onNotification: (n) {
                final f = n.metrics.extentAfter > 1;
                if (f != _fade) WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? setState(() => _fade = f) : null);
                return false;
              },
              child: NotificationListener<ScrollUpdateNotification>(
                onNotification: (n) {
                  final f = n.metrics.extentAfter > 1;
                  if (f != _fade) setState(() => _fade = f);
                  return false;
                },
                child: ShaderMask(
                  blendMode: BlendMode.dstIn,
                  shaderCallback: (r) => LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: [0, r.height <= 40 ? 0.5 : 1 - 40 / r.height, 1],
                    colors: [Colors.white, Colors.white, _fade ? const Color(0x00FFFFFF) : Colors.white],
                  ).createShader(r),
                  child: SingleChildScrollView(
                    controller: _scroll,
                    child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    return Shortcuts(
      shortcuts: const {SingleActivator(LogicalKeyboardKey.escape): DismissIntent()},
      child: Actions(
        actions: {DismissIntent: CallbackAction<DismissIntent>(onInvoke: (_) => _close())},
        child: Focus(
          autofocus: true,
          child: Stack(children: [
            // The page under the header dims a little; a tap or the start of a scroll closes the menu.
            Positioned(
              left: 0,
              right: 0,
              top: route.headerBottom,
              bottom: 0,
              child: FadeTransition(
                opacity: a,
                child: GestureDetector(
                  key: const ValueKey('categories-menu-barrier'),
                  behavior: HitTestBehavior.opaque,
                  onTap: _close,
                  onVerticalDragStart: (_) => _close(),
                  onHorizontalDragStart: (_) => _close(),
                  child: ColoredBox(color: c.overlay.withValues(alpha: dark ? 0.2 : 0.1)),
                ),
              ),
            ),
            Positioned(
              top: top,
              right: right,
              width: width,
              child: AnimatedBuilder(
                animation: a,
                builder: (context, child) {
                  final v = a.value;
                  final closing = route.animation!.status == AnimationStatus.reverse;
                  final scale = reduce ? 1.0 : (closing ? 0.96 + 0.04 * v : 0.92 + 0.08 * v);
                  return Opacity(
                    opacity: v.clamp(0.0, 1.0),
                    child: Transform.scale(scale: scale, alignment: Alignment.topRight, child: child),
                  );
                },
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(SwRadius.lg),
                    boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: dark ? 0.5 : 0.18), blurRadius: 60, offset: const Offset(0, 24))],
                  ),
                  child: Semantics(
                    scopesRoute: true,
                    namesRoute: true,
                    explicitChildNodes: true,
                    label: route.label,
                    child: Material(type: MaterialType.transparency, child: card),
                  ),
                ),
              ),
            ),
          ]),
        ),
      ),
    );
  }

  /// Overflowing: cut the card mid-row (not between rows) so the next row peeks out under the fade.
  double _maxHeight(BuildContext context, double limit) {
    final scaler = MediaQuery.textScalerOf(context);
    double line(TextStyle st) => scaler.scale(st.fontSize! * (st.height ?? 1.3));
    final rowH = menuRowHeight(context);
    var y = SwSpace.s4 + line(context.type.label) + SwSpace.s1;
    var best = limit;
    var total = 0.0;
    for (final (gi, g) in widget.route.groups.indexed) {
      if (gi > 0) y += SwSpace.s2 + 1;
      if (g.label != null) y += SwSpace.s2 + line(context.type.labelS);
      for (final _ in g.entries) {
        if (y + rowH * 0.55 <= limit) best = y + rowH * 0.55; // the last row that can show half of itself
        y += rowH;
      }
    }
    total = y + SwSpace.s2;
    return total <= limit ? limit : best;
  }

  /// Rows rise 4 dp and fade in, 15 ms apart (capped at 8). Reduce Motion: no stagger.
  Widget _stagger(int i, Widget child) {
    final start = math.min(i, 8) * 15 / _rows.duration!.inMilliseconds;
    final end = math.min(1.0, start + 180 / _rows.duration!.inMilliseconds);
    final t = CurvedAnimation(parent: _rows, curve: Interval(start, end, curve: SwMotion.atelier));
    return AnimatedBuilder(
      animation: t,
      builder: (_, ch) => Opacity(opacity: t.value, child: Transform.translate(offset: Offset(0, 4 * (1 - t.value)), child: ch)),
      child: child,
    );
  }

  Widget _row(MenuEntry e) {
    final c = context.sw;
    final s = ref.s;
    final cat = e.category;
    final link = e.link == null ? null : _links[e.link];
    if (cat == null && link == null) return const SizedBox.shrink();
    final label = cat?.str('name') ?? s(link!.$1);
    final icon = cat != null ? categoryIconData(cat.strN('icon')) : link!.$2;
    final pending = _pending == e.id;
    return _MenuRow(
      key: ValueKey('menu-${e.id}'),
      label: label,
      icon: icon,
      chevron: e.hasChildren,
      pending: pending,
      enabled: _pending == null,
      semanticLabel: e.hasChildren ? '$label, ${s('menu.hasSubcategories')}' : label,
      onTap: () => _tap(e),
      color: c,
    );
  }
}

/// Menu row height: 52 dp, growing with large text so the label never clips.
double menuRowHeight(BuildContext context) {
  final t = context.type.bodyL;
  return math.max(52.0, MediaQuery.textScalerOf(context).scale(17 * (t.height ?? 1.3)) + 24);
}

/// 52 dp row: 24 dp line icon (our gold loader while its list prefetches), 17 sp label, › for parents.
class _MenuRow extends StatefulWidget {
  const _MenuRow({super.key, required this.label, required this.icon, required this.chevron, required this.pending, required this.enabled, required this.semanticLabel, required this.onTap, required this.color});
  final String label, semanticLabel;
  final IconData icon;
  final bool chevron, pending, enabled;
  final VoidCallback onTap;
  final SwColors color;
  @override
  State<_MenuRow> createState() => _MenuRowState();
}

class _MenuRowState extends State<_MenuRow> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final c = widget.color;
    final t = context.type.bodyL.copyWith(color: c.ink, fontWeight: FontWeight.w500, fontSize: 17);
    final h = menuRowHeight(context);
    return Semantics(
      button: true,
      enabled: widget.enabled || widget.pending,
      label: widget.semanticLabel,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: widget.enabled ? (_) => setState(() => _down = true) : null,
        onTapCancel: () => setState(() => _down = false),
        onTapUp: (_) => setState(() => _down = false),
        onTap: widget.enabled ? widget.onTap : null,
        child: AnimatedContainer(
          duration: SwMotion.fast,
          height: h,
          color: _down || widget.pending ? c.ink.withValues(alpha: 0.05) : Colors.transparent,
          padding: const EdgeInsets.only(left: 22, right: 20),
          child: AnimatedScale(
            scale: _down && !context.reduceMotion ? SwMotion.pressScale + 0.01 : 1,
            duration: SwMotion.fast,
            curve: SwMotion.atelier,
            alignment: Alignment.centerLeft,
            child: AnimatedOpacity(
              opacity: widget.enabled || widget.pending ? 1 : 0.5,
              duration: SwMotion.fast,
              child: Row(children: [
                SizedBox.square(
                  dimension: 24,
                  child: PendingSwap(pending: widget.pending, size: ALoaderSize.md, child: Icon(widget.icon, size: 24, color: c.ink)),
                ),
                const SizedBox(width: SwSpace.s4),
                Expanded(child: Text(widget.label, style: t, maxLines: 1, overflow: TextOverflow.ellipsis)),
                if (widget.chevron) Icon(Ic.chevronRight, size: 16, color: c.muted),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/* ------------------------------------------------------------------ all categories */

/// The whole tree: roots as section headers ("View all" on the right), their children as rows. A child with
/// more inside opens the drawer; a leaf prefetches (our loader in the row) and opens its list.
Future<void> showAllCategoriesSheet(BuildContext context, WidgetRef ref, List<Json> roots, {List<String> quickFilters = const ['new_in', 'best_sellers', 'sale']}) {
  return showSwSheet<void>(context, title: ref.s('menu.allTitle'), expand: true, builder: (ctx) => _AllCategories(roots: roots, quickFilters: quickFilters));
}

class _AllCategories extends ConsumerStatefulWidget {
  const _AllCategories({required this.roots, required this.quickFilters});
  final List<Json> roots;
  final List<String> quickFilters;
  @override
  ConsumerState<_AllCategories> createState() => _AllCategoriesState();
}

class _AllCategoriesState extends ConsumerState<_AllCategories> {
  String? _pending;

  Future<void> _open(Json c) async {
    if (_pending != null) return;
    HapticFeedback.selectionClick();
    if (c.flag('hasChildren')) {
      unawaited(showCategoryDrawer(context, ref, c, quickFilters: widget.quickFilters));
      return;
    }
    setState(() => _pending = c.str('id'));
    final route = ModalRoute.of(context);
    final nav = Navigator.of(context);
    await openCategory(context, ref, slug: c.str('slug'), title: c.str('name'));
    await Future<void>.delayed(SwMotion.slow);
    if (route != null && route.isActive) nav.removeRoute(route);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.sw;
    final s = ref.s;
    return ListView(
      padding: EdgeInsets.only(bottom: SwSpace.s6 + MediaQuery.paddingOf(context).bottom),
      children: [
        for (final r in widget.roots) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(SwSpace.s5, SwSpace.s5, SwSpace.s3, SwSpace.s1),
            child: Row(children: [
              Expanded(child: Semantics(header: true, child: Text(caps(r.str('name')), style: context.type.label.copyWith(color: c.muted)))),
              TextButton(
                onPressed: () async {
                  setState(() => _pending = r.str('id'));
                  final route = ModalRoute.of(context);
                  final nav = Navigator.of(context);
                  await openCategory(context, ref, slug: r.str('slug'), title: r.str('name'));
                  await Future<void>.delayed(SwMotion.slow);
                  if (route != null && route.isActive) nav.removeRoute(route);
                },
                child: PendingSwap(pending: _pending == r.str('id'), size: ALoaderSize.xs, child: Text(s('common.viewAll'), style: context.type.labelS.copyWith(color: c.ink, decoration: TextDecoration.underline))),
              ),
            ]),
          ),
          for (final k in r.list('children').isEmpty ? [r] : r.list('children'))
            _MenuRow(
              key: ValueKey('all-${k.str('id')}'),
              label: k.str('name'),
              icon: categoryIconData(k.strN('icon') ?? r.strN('icon')),
              chevron: k.flag('hasChildren'),
              pending: _pending == k.str('id'),
              enabled: _pending == null,
              semanticLabel: k.flag('hasChildren') ? '${k.str('name')}, ${s('menu.hasSubcategories')}' : k.str('name'),
              onTap: () => _open(k),
              color: c,
            ),
          Divider(height: 1, thickness: 1, color: c.hairline, indent: SwSpace.s5, endIndent: SwSpace.s5),
        ],
      ],
    );
  }
}
