import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:roj_flutter/core/api.dart';
import 'package:roj_flutter/design/theme.dart';
import 'package:roj_flutter/ui/sw_image.dart';
import 'package:video_player/video_player.dart';
import '../shared/video_sources.dart';

/// Only the selected page owns a decoder. Its gallery photo stays visible
/// until playback advances, including on slow connections and player errors.
class HeroFilm extends StatefulWidget {
  const HeroFilm({super.key, required this.media, required this.photo, required this.playing, required this.selected});

  final Json media;
  final Json? photo;
  final ValueListenable<bool> playing;
  final bool selected;

  @override
  State<HeroFilm> createState() => _HeroFilmState();
}

class _HeroFilmState extends State<HeroFilm> {
  VideoPlayerController? _player;
  bool _ready = false;
  bool _revealed = false;
  bool _failed = false;
  int _source = 0;

  @override
  void initState() {
    super.initState();
    widget.playing.addListener(_sync);
    _sync();
  }

  @override
  void didUpdateWidget(HeroFilm old) {
    super.didUpdateWidget(old);
    if (widget.playing != old.playing) {
      old.playing.removeListener(_sync);
      widget.playing.addListener(_sync);
    }
    if (!widget.selected || widget.media.str('url') != old.media.str('url')) {
      _release();
      _failed = false;
      _source = 0;
    }
    _sync();
  }

  void _release() {
    final player = _player;
    _player = null;
    _ready = _revealed = false;
    player?.removeListener(_onFrame);
    player?.dispose();
  }

  @override
  void dispose() {
    widget.playing.removeListener(_sync);
    _release();
    super.dispose();
  }

  void _onFrame() {
    final player = _player;
    if (player == null || !mounted) return;
    if (player.value.hasError) {
      _fail(player);
    } else if (!_revealed && player.value.position >= const Duration(milliseconds: 100)) {
      setState(() => _revealed = true);
    }
  }

  void _fail(VideoPlayerController player) {
    if (_player != player || !mounted) return;
    setState(() => _failed = true);
    // A player can report an error from inside its own listener.
    scheduleMicrotask(() {
      if (_player != player || !mounted) return;
      _release();
      if (++_source < videoSources(widget.media).length) {
        _failed = false;
        _sync();
      }
    });
  }

  Future<void> _sync() async {
    if (!widget.selected || _failed) return;
    final current = _player;
    if (current == null && !widget.playing.value) return;
    final sources = videoSources(widget.media);
    if (_source >= sources.length) return;
    final player = current ?? clipPlayer(sources[_source]);
    try {
      if (current == null) {
        _player = player;
        await player.initialize().timeout(const Duration(seconds: 4));
        if (_player != player) return;
        await player.setVolume(0);
        if (_player != player) return;
        await player.setLooping(true);
        if (_player != player) return;
        player.addListener(_onFrame);
        setState(() => _ready = true);
      }
      if (!_ready || player.value.isPlaying == widget.playing.value) return;
      if (widget.playing.value) {
        await player.play();
      } else {
        await player.pause();
      }
    } catch (_) {
      _fail(player);
    }
  }

  @override
  Widget build(BuildContext context) {
    final player = _player;
    final show = _ready && !_failed && player != null;
    final duration = context.reduceMotion ? Duration.zero : const Duration(milliseconds: 300);
    return Stack(
      fit: StackFit.expand,
      children: [
        if (show)
          FittedBox(
            fit: BoxFit.cover,
            clipBehavior: Clip.hardEdge,
            child: SizedBox.fromSize(size: player.value.size, child: VideoPlayer(player)),
          ),
        AnimatedOpacity(
          opacity: show && _revealed ? 0 : 1,
          duration: duration,
          curve: Curves.easeInOut,
          child: AnimatedScale(
            scale: widget.selected || context.reduceMotion ? 1 : 1.06,
            duration: duration,
            child: SwImage(widget.photo ?? widget.media, aspectRatio: null, radius: 0, dark: true),
          ),
        ),
      ],
    );
  }
}
