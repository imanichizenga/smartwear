'use client';

import { forwardRef, useEffect, useImperativeHandle, useRef, useEffectEvent } from 'react';
import type HlsType from 'hls.js';

import { list, obj, strN, type Json } from '@/lib/json';

export function smallVideo(media: Json | null) {
  return strN(list(obj(media, 'sources'), 'mp4').find((r) => r.width <= 360), 'url');
}

export interface StreamVideoProps {
  hls?: string | null;
  low?: string | null;
  mp4?: string | null;
  poster?: string | null;
  /** On screen and allowed to play. */
  active: boolean;
  /** Adjacent to the active look: buffer ahead so a swipe starts instantly. */
  near: boolean;
  muted: boolean;
  className?: string;
  onBuffering?: (b: boolean) => void;
  onPlaying?: () => void;
  onEmpty?: () => void;
  onError?: () => void;
}

let hlsModule: Promise<typeof HlsType> | null = null;
const loadHls = () => (hlsModule ??= import('hls.js/light').then((m) => m.default));

export const StreamVideo = forwardRef<HTMLVideoElement | null, StreamVideoProps>(function StreamVideo({ hls, mp4, low, poster, active, near, muted, className, onBuffering, onPlaying, onEmpty, onError }, fwd) {
  const ref = useRef<HTMLVideoElement>(null);
  useImperativeHandle(fwd, () => ref.current as HTMLVideoElement, []);
  const wanted = active || near;
  const attempt = useEffectEvent(() => {
    const video = ref.current;
    if (!video || !active || document.hidden) return;
    video.muted = muted;
    void video.play().catch((err) => {
      if (err.name === 'NotAllowedError' && !video.muted && ref.current === video) {
        video.muted = true;
        void video.play().catch(() => undefined);
      }
    });
  });
  const foreground = useEffectEvent(() => active && !document.hidden);
  const failed = useEffectEvent(() => onError?.());

  // A short progressive clip starts in a single request. Move down a rendition
  // on a sustained stall, then try the adaptive stream. Never retry indefinitely.
  useEffect(() => {
    const v = ref.current;
    if (!v || !wanted) return;
    const connection = (navigator as Navigator & { connection?: { saveData?: boolean; effectiveType?: string } }).connection;
    const slow = connection?.saveData || /2g|3g/.test(connection?.effectiveType ?? '');
    const sources = [...new Set(slow ? [low, mp4, hls] : [mp4, low, hls])].filter((s): s is string => !!s);
    let player: HlsType | undefined;
    let cancelled = false;
    let resume = 0;
    let last = performance.now();
    let ended = false;
    const progress = () => { last = performance.now(); };
    const ready = () => {
      if (resume && resume < v.duration) v.currentTime = resume;
      resume = 0;
      attempt();
    };
    const advance = () => {
      if (cancelled || ended) return;
      progress();
      resume = v.currentTime || resume;
      const src = sources.shift();
      if (!src) {
        ended = true;
        player?.destroy();
        failed();
        return;
      }
      if (src === hls && !v.canPlayType('application/vnd.apple.mpegurl')) {
        void loadHls().then((Hls) => {
          if (cancelled || ended) return;
          if (!Hls.isSupported()) return advance();
          player = new Hls({ capLevelToPlayerSize: true, startLevel: 0, maxBufferLength: 12, maxMaxBufferLength: 20, backBufferLength: 5 });
          player.on(Hls.Events.ERROR, (_, e) => { if (e.fatal) advance(); });
          player.attachMedia(v);
          player.loadSource(src);
          attempt();
        }).catch(advance);
      } else {
        v.src = src;
        attempt();
      }
    };
    const retry = () => { if (!player && v.error) advance(); };
    v.addEventListener('error', retry);
    v.addEventListener('loadedmetadata', ready);
    v.addEventListener('timeupdate', progress);
    const timer = window.setInterval(() => {
      if (!foreground() || v.seeking) return progress();
      if (v.paused && v.readyState >= 2) return;
      if (performance.now() - last > (sources.length ? 4500 : 15000)) advance();
    }, 1000);
    advance();
    return () => {
      cancelled = true;
      clearInterval(timer);
      v.removeEventListener('error', retry);
      v.removeEventListener('loadedmetadata', ready);
      v.removeEventListener('timeupdate', progress);
      player?.destroy();
      v.removeAttribute('src');
      v.load();
    };
  }, [hls, mp4, low, wanted]);

  useEffect(() => {
    const v = ref.current;
    if (!v) return;
    const sync = () => {
      if (active && !document.hidden) attempt();
      else v.pause();
    };
    sync();
    document.addEventListener('visibilitychange', sync);
    document.addEventListener('touchend', syncIfBlocked, { passive: true });
    function syncIfBlocked() {
      if (v?.paused && active) sync();
    }
    return () => {
      document.removeEventListener('visibilitychange', sync);
      document.removeEventListener('touchend', syncIfBlocked);
    };
  }, [active, muted]);

  return (
    <video
      ref={ref}
      poster={poster ?? undefined}
      className={className}
      loop
      playsInline
      autoPlay={active}
      muted={muted}
      preload={active ? 'auto' : near ? 'metadata' : 'none'}
      onWaiting={() => onBuffering?.(true)}
      onEmptied={onEmpty}
      onPlaying={() => {
        onBuffering?.(false);
        onPlaying?.();
      }}
      onCanPlay={() => onBuffering?.(false)}
    />
  );
});
