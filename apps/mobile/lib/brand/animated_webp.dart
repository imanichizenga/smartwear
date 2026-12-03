import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Where an animated image's bytes come from: a bundled asset, or a URL (uploaded override) with the asset as
/// fallback when the network fails.
@immutable
class WebpSource {
  const WebpSource.asset(this.asset) : url = null;
  const WebpSource.network(String this.url, {required this.asset});
  final String asset;
  final String? url;

  Future<ByteData> load(AssetBundle bundle) async {
    if (url != null) {
      try {
        return await NetworkAssetBundle(Uri.parse(url!)).load(url!);
      } catch (_) {
        // fall back to the bundled file
      }
    }
    return bundle.load(asset);
  }

  String get key => url ?? asset;
  @override
  bool operator ==(Object other) => other is WebpSource && other.asset == asset && other.url == url;
  @override
  int get hashCode => Object.hash(asset, url);
}

/// One decoded frame.
class WebpFrame {
  WebpFrame(this.image, this.duration);
  final ui.Image image;
  final Duration duration;
}

/// Fully decoded, shared frames for small looping animations (the loader): every [AnimatedWebp] of the same
/// source and pixel width uses one decode, ref-counted and released when the last one goes.
class LoaderFrames {
  LoaderFrames._(this.frames, this.loop);
  final List<WebpFrame> frames;
  final Duration loop;
  int _refs = 0;

  static final Map<String, Future<LoaderFrames>> _cache = {};
  static final Map<String, LoaderFrames> _ready = {};

  static String _key(WebpSource s, int width) => '${s.key}@$width';

  /// Frames already decoded (so a loader can paint on its very first frame).
  static LoaderFrames? peek(WebpSource s, int width) => _ready[_key(s, width)];

  static Future<LoaderFrames> obtain(WebpSource s, int width, AssetBundle bundle) {
    final k = _key(s, width);
    return _cache.putIfAbsent(k, () async {
      try {
      final data = await s.load(bundle);
      final codec = await ui.instantiateImageCodec(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), targetWidth: width, targetHeight: width);
      final frames = <WebpFrame>[];
      var total = Duration.zero;
      for (var i = 0; i < codec.frameCount; i++) {
        final fi = await codec.getNextFrame();
        frames.add(WebpFrame(fi.image, fi.duration));
        total += fi.duration;
      }
      codec.dispose();
      final lf = LoaderFrames._(frames, total == Duration.zero ? const Duration(seconds: 2) : total);
      _ready[k] = lf;
      return lf;
      } catch (_) {
        _cache.remove(k); // let the next instance retry; this one shows nothing rather than failing
        return LoaderFrames._(const <WebpFrame>[], Duration.zero);
      }
    });
  }

  /// Decode ahead of time (startup), so the first tap never shows an empty loader slot.
  static Future<void> precache(WebpSource s, int width, AssetBundle bundle) => obtain(s, width, bundle).then((f) {
        if (f.frames.isNotEmpty) f._refs++;
      });

  void retain() => _refs++;
  void release(WebpSource s, int width) {
    _refs--;
    if (_refs > 0) return;
    final k = _key(s, width);
    _cache.remove(k);
    _ready.remove(k);
    for (final f in frames) {
      f.image.dispose();
    }
  }

  /// Frame for a shared clock, so every loader on screen moves in step (like same-URL images on the web).
  WebpFrame at(Duration elapsed) {
    if (frames.length == 1 || loop == Duration.zero) return frames.first;
    var t = elapsed.inMicroseconds % loop.inMicroseconds;
    for (final f in frames) {
      if (t < f.duration.inMicroseconds) return f;
      t -= f.duration.inMicroseconds;
    }
    return frames.last;
  }

  @visibleForTesting
  static void clear() {
    _cache.clear();
    _ready.clear();
  }
}

/// An animated WebP that `Image.asset` can't do: play once and hold the last frame (with [onComplete]), or loop.
///
/// * Decodes at [size] × device pixel ratio ([cacheWidth]); loops share one [LoaderFrames] decode per size.
/// * Play-once decodes progressively (one frame in memory at a time). [skipToEnd] jumps to the final frame.
/// * Ticks only while its TickerMode is on (offstage tabs, background: paused).
class AnimatedWebp extends StatefulWidget {
  const AnimatedWebp({super.key, required this.source, required this.size, this.loop = true, this.onComplete, this.skipToEnd = false, this.paused = false, this.placeholder});

  final WebpSource source;
  final double size;

  /// false → play once, hold the last frame, call [onComplete].
  final bool loop;
  final VoidCallback? onComplete;
  final bool skipToEnd;
  final bool paused;

  /// Shown until the first frame is decoded (play-once: a static image of the first frame's place).
  final Widget? placeholder;

  @override
  State<AnimatedWebp> createState() => _AnimatedWebpState();
}

class _AnimatedWebpState extends State<AnimatedWebp> with SingleTickerProviderStateMixin {
  static final Stopwatch _clock = Stopwatch()..start();

  Ticker? _ticker;
  LoaderFrames? _shared;
  WebpSource? _sharedSource;
  int _sharedWidth = 0;
  bool _decoding = false;
  int _width = 0;
  ui.Image? _image; // play-once: current frame
  ui.Codec? _codec;
  Timer? _next;
  bool _done = false;
  int _shown = 0;

  int _cacheWidth(BuildContext context) => (widget.size * MediaQuery.devicePixelRatioOf(context)).round().clamp(1, 4096);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final w = _cacheWidth(context);
    if (w != _width) {
      _width = w;
      _start();
    }
  }

  @override
  void didUpdateWidget(AnimatedWebp old) {
    super.didUpdateWidget(old);
    if (old.source != widget.source || old.loop != widget.loop) {
      _start();
    } else if (!old.skipToEnd && widget.skipToEnd && !widget.loop) {
      _jumpToEnd();
    }
    if (old.paused != widget.paused) _syncTicker();
  }

  void _start() {
    _stop();
    if (widget.loop) {
      final src = widget.source;
      final w = _width;
      final ready = LoaderFrames.peek(src, w);
      if (ready != null) {
        _hold(ready, src, w);
      } else {
        LoaderFrames.obtain(src, w, DefaultAssetBundle.of(context)).then((f) {
          if (!mounted || src != widget.source || w != _width || f.frames.isEmpty || _shared != null) return;
          setState(() => _hold(f, src, w));
          _syncTicker();
        });
      }
      _ticker ??= createTicker((_) => setState(() {}));
      _syncTicker();
    } else {
      _playOnce();
    }
  }

  void _hold(LoaderFrames f, WebpSource src, int w) {
    _shared = f..retain();
    _sharedSource = src;
    _sharedWidth = w;
  }

  void _syncTicker() {
    final t = _ticker;
    if (t == null) return;
    final run = widget.loop && _shared != null && !widget.paused;
    if (run && !t.isActive) t.start();
    if (!run && t.isActive) t.stop();
  }

  Future<void> _playOnce() async {
    final src = widget.source;
    try {
      final data = await src.load(DefaultAssetBundle.of(context));
      final codec = await ui.instantiateImageCodec(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), targetWidth: _width, targetHeight: _width);
      if (!mounted || src != widget.source) {
        codec.dispose();
        return;
      }
      _codec = codec;
      _shown = 0;
      if (widget.skipToEnd) {
        await _jumpToEnd();
      } else {
        await _advance();
      }
    } catch (_) {
      _finish(); // unreadable file: never hold the app on it
    }
  }

  Future<void> _advance() async {
    final codec = _codec;
    if (codec == null || _done || _decoding) return;
    _decoding = true;
    final ui.FrameInfo fi;
    try {
      fi = await codec.getNextFrame();
    } finally {
      _decoding = false;
    }
    if (!mounted || codec != _codec) {
      fi.image.dispose();
      return;
    }
    _shown++;
    _setImage(fi.image);
    if (_shown >= codec.frameCount) {
      _finish();
    } else if (widget.skipToEnd) {
      await _jumpToEnd();
    } else {
      _next = Timer(fi.duration, () => unawaited(_advance()));
    }
  }

  /// Decode straight through to the final frame and hold it. If a frame is being decoded right now, [_advance]
  /// sees skipToEnd when it lands and comes back here.
  Future<void> _jumpToEnd() async {
    final codec = _codec;
    if (codec == null || _done || _decoding) return;
    _next?.cancel();
    _decoding = true;
    ui.FrameInfo? last;
    try {
      while (_shown < codec.frameCount) {
        last?.image.dispose();
        last = await codec.getNextFrame();
        _shown++;
        if (!mounted || codec != _codec) {
          last.image.dispose();
          return;
        }
      }
    } finally {
      _decoding = false;
    }
    if (last != null) _setImage(last.image);
    _finish();
  }

  void _setImage(ui.Image img) {
    final old = _image;
    setState(() => _image = img);
    old?.dispose();
  }

  void _finish() {
    if (_done) return;
    _done = true;
    _codec?.dispose();
    _codec = null;
    widget.onComplete?.call();
  }

  void _stop() {
    _next?.cancel();
    _codec?.dispose();
    _codec = null;
    _done = false;
    _decoding = false;
    if (_shared != null) _shared!.release(_sharedSource!, _sharedWidth);
    _shared = null;
    _sharedSource = null;
  }

  @override
  void dispose() {
    _stop();
    _ticker?.dispose();
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ui.Image? img = widget.loop ? _shared?.at(_clock.elapsed).image : _image;
    final box = SizedBox.square(dimension: widget.size, child: img == null ? widget.placeholder : RawImage(image: img, width: widget.size, height: widget.size, filterQuality: FilterQuality.medium));
    return RepaintBoundary(child: box);
  }
}
