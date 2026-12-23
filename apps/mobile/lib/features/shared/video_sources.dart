import 'package:roj_flutter/core/api.dart';
import 'package:video_player/video_player.dart';

/// Short looks can start directly from the fast-start MP4. Keep the smaller
/// rendition and the adaptive playlist available for a slow or failing source.
List<Uri> videoSources(Json media) {
  final mp4 = media.obj('sources')?.list('mp4') ?? const <Json>[];
  return <Uri>{
    for (final url in [
      media.str('url'),
      for (final rung in mp4)
        if (rung.integer('width') <= 360) rung.str('url'),
      media.str('hlsUrl'),
    ])
      if (Uri.tryParse(url) case final uri? when uri.hasAuthority) uri,
  }.toList();
}

VideoPlayerController clipPlayer(Uri uri) => VideoPlayerController.networkUrl(
  uri,
  formatHint: uri.path.endsWith('.m3u8') ? VideoFormat.hls : null,
  videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
);
