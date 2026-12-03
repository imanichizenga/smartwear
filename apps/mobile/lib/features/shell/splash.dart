import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../brand/a_loader.dart';
import '../../brand/animated_webp.dart';
import '../../brand/brand.dart';
import '../../brand/wordmark.dart';
import '../../core/providers.dart';
import '../../design/theme.dart';

/// Whether the splash may hand over (the intro has played, been skipped, or hit its cap). The router waits on
/// this and on the session; both happen in parallel, so the intro never adds to the time the session needs.
final splashDoneProvider = NotifierProvider<SplashDone, bool>(SplashDone.new);

class SplashDone extends Notifier<bool> {
  @override
  bool build() => false;
  void done() {
    if (!state) state = true;
  }
}

/// Cold start only (the router opens here once per process).
///
/// * Room Of Jeans: black, the intro animation (152 dp box, the same box the native launch screen draws the static
///   logo in) plays once and holds its last frame; a tap skips to the end; hard cap 3.4 s; Reduce Motion shows the
///   still logo for 0.6 s. Light status-bar icons.
/// * Atelier (classic): the xl Atelier A and SMARTWEAR, exactly as before; hands over as soon as the session is ready.
class SplashScreen extends ConsumerStatefulWidget {
  const SplashScreen({super.key});
  @override
  ConsumerState<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends ConsumerState<SplashScreen> {
  Timer? _cap;
  bool _skip = false;

  @override
  void initState() {
    super.initState();
    // Never block on the network: the session restores from secure storage (cached user, no /me wait) and the
    // config comes from its cache or safe defaults. The router leaves the splash as soon as the session is
    // ready; if storage is unusually slow, we stop waiting after 1.2 s.
    final session = ref.read(sessionProvider.notifier);
    session.restore().timeout(const Duration(milliseconds: 1200), onTimeout: session.markReady).catchError((_) => session.markReady());
    ref.read(configProvider.future).ignore();
    // The version comes from the config cached on the device, so the first frame already knows it.
    if (!ref.read(brandProvider).isRoj) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _done());
    } else {
      _cap = Timer(RojAssets.introCap, _done);
      // Warm the loader the first screen will most likely show.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final dpr = MediaQuery.devicePixelRatioOf(context);
        LoaderFrames.precache(WebpSource.asset(Brand.loaderAsset(ALoaderSize.md.px, dpr)), (ALoaderSize.md.px * dpr).round(), DefaultAssetBundle.of(context)).ignore();
      });
    }
  }

  void _done() {
    _cap?.cancel();
    if (mounted) ref.read(splashDoneProvider.notifier).done();
  }

  @override
  void dispose() {
    _cap?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final brand = ref.watch(brandProvider);
    if (!brand.isRoj) {
      return Scaffold(
        body: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            ALoader(size: ALoaderSize.xl, semanticLabel: brand.name),
            const SizedBox(height: SwSpace.s8),
            BrandWordmark(style: context.type.titleS.copyWith(letterSpacing: 13 * 0.28 * 1, fontSize: 13)),
          ]),
        ),
      );
    }
    const box = RojAssets.splashBox;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final logo = Image.asset(RojAssets.logo, width: box, height: box, cacheWidth: (box * dpr).round(), filterQuality: FilterQuality.medium, gaplessPlayback: true);
    final Widget art;
    if (context.reduceMotion) {
      art = _ReducedMotionHold(onDone: _done, child: logo);
    } else {
      art = AnimatedWebp(
        source: brand.introUrl != null ? WebpSource.network(brand.introUrl!, asset: RojAssets.intro) : const WebpSource.asset(RojAssets.intro),
        size: box,
        loop: false,
        skipToEnd: _skip,
        placeholder: logo,
        // Hold the final frame a moment, so the name can be read before the app appears.
        onComplete: () => Future<void>.delayed(RojAssets.introPlay - RojAssets.introReveal, _done),
      );
    }
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light.copyWith(statusBarColor: Colors.transparent, systemNavigationBarColor: Colors.black),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          if (_skip) return _done();
          setState(() => _skip = true);
        },
        child: ColoredBox(
          color: Colors.black,
          child: Center(child: Semantics(label: brand.name, image: true, child: art)),
        ),
      ),
    );
  }
}

class _ReducedMotionHold extends StatefulWidget {
  const _ReducedMotionHold({required this.onDone, required this.child});
  final VoidCallback onDone;
  final Widget child;
  @override
  State<_ReducedMotionHold> createState() => _ReducedMotionHoldState();
}

class _ReducedMotionHoldState extends State<_ReducedMotionHold> {
  late final Timer _t;
  @override
  void initState() {
    super.initState();
    _t = Timer(RojAssets.introReducedMotion, widget.onDone);
  }

  @override
  void dispose() {
    _t.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
