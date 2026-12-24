'use client';

import { useEffect, useRef, useState, useSyncExternalStore } from 'react';
import { createPortal } from 'react-dom';
import { useRouter } from 'next/navigation';
import { api } from '@/lib/api';
import { useT } from '@/lib/hooks';
import { getSession } from '@/lib/session';
import { int, list, obj, str, strN, type Json } from '@/lib/json';
import { linkHref } from '@/lib/nav';
import { ProductRail } from '../product/product-card';
import { FrostedPill, SocialCaption, SourceBadge, SourceRing, socialAgo, sourceOf, sourceSolid, storyLabel, viewOnKey } from '../social/social';
import { ALoader } from '../ui/aloader';
import { SwButton } from '../ui/button';
import { cn } from '../ui/cn';
import { Ic, Icon } from '../ui/icons';
import { openSheet } from '../ui/overlay';
import { smallVideo, StreamVideo } from '../ui/stream-video';
import { SwImage } from '../ui/sw-image';

let state: { stories: Json[]; start: number } | null = null;
const subs = new Set<() => void>();
const emit = () => subs.forEach((f) => f());
export function openStories(stories: Json[], start: number) {
  state = { stories, start };
  emit();
}
const close = () => {
  state = null;
  emit();
};

export function useStoriesOpen() {
  return useSyncExternalStore(
    (f) => { subs.add(f); return () => { subs.delete(f); }; },
    () => state !== null,
    () => false,
  );
}

export function StoriesHost() {
  const s = useSyncExternalStore(
    (f) => {
      subs.add(f);
      return () => void subs.delete(f);
    },
    () => state,
    () => null,
  );
  if (!s || typeof document === 'undefined') return null;
  return createPortal(<Viewer key={s.start + ':' + s.stories.length} stories={s.stories} start={s.start} />, document.body);
}

/* Stories sound: muted until the shopper unmutes once, then remembered for the session. */
let storyMuted = true;
const muteSubs = new Set<() => void>();
const setStoryMuted = (v: boolean) => {
  storyMuted = v;
  muteSubs.forEach((f) => f());
};
const useStoryMuted = () => useSyncExternalStore((f) => (muteSubs.add(f), () => void muteSubs.delete(f)), () => storyMuted, () => true);

const expired = (it: Json) => {
  const e = strN(it, 'expiresAt');
  return !!e && new Date(e).getTime() < Date.now();
};

/**
 * Full-screen stories: tap right/left to move, hold to pause (chrome hides), swipe down (or Esc) to close, swipe
 * sideways between groups (cube rotation; a fade with Reduce Motion). Videos follow their own duration.
 */
function Viewer({ stories, start }: { stories: Json[]; start: number }) {
  const t = useT();
  const router = useRouter();
  const isMuted = useStoryMuted();
  const [story, setStory] = useState(start);
  const [dir, setDir] = useState<'next' | 'prev' | null>(null);
  const [item, setItem] = useState(0);
  const [progress, setProgress] = useState(0);
  const [held, setHeld] = useState(false);
  const [buffering, setBuffering] = useState(false);
  const [drag, setDrag] = useState(0);
  const paused = useRef(false);
  const touch = useRef<{ x: number; y: number } | null>(null);
  const video = useRef<HTMLVideoElement | null>(null);
  const items = list(stories[story], 'items');
  const cur = items[item] ?? {};
  const st = stories[story] ?? {};
  const source = sourceOf(st);
  const isVideo = str(cur, 'type') === 'VIDEO' || str(obj(cur, 'media') ?? {}, 'type') === 'VIDEO';
  const duration = int(cur, 'durationMs', 5000);

  const toGroup = (i: number) => {
    if (i < 0) return;
    if (i >= stories.length) return close();
    setDir(i > story ? 'next' : 'prev');
    setStory(i);
    setItem(0);
  };
  const next = () => {
    let n = item + 1;
    while (n < items.length && expired(items[n]!)) n++; // expired while open: skip (the current one finished)
    if (n < items.length) setItem(n);
    else toGroup(story + 1);
  };
  const prev = () => {
    if (item > 0) setItem(item - 1);
    else toGroup(story - 1);
  };
  const hold = (on: boolean) => {
    paused.current = on;
    setHeld(on);
  };

  useEffect(() => {
    if (!items.length) return close();
    if (getSession().signedIn) void api.post(`/stories/${str(stories[story], 'id')}/seen`).catch(() => undefined);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [story]);

  useEffect(() => {
    let raf = 0;
    let last = 0;
    let lastVideo = 0;
    const tick = (now: number) => {
      if (!last) {
        setProgress(0);
        last = now;
      }
      const dt = now - last;
      last = now;
      if (!paused.current && !document.hidden) {
        const v = video.current;
        if (isVideo && v && v.duration > 0) {
          // Progress follows playback; the player loops, so a wrap means the clip ended.
          const p = v.currentTime / v.duration;
          if (p + 0.2 < lastVideo) {
            queueMicrotask(next);
            return;
          }
          lastVideo = p;
          setProgress(p);
        } else if (!isVideo) {
          setProgress((p) => {
            const np = p + dt / duration;
            if (np >= 1) {
              queueMicrotask(next);
              return 1;
            }
            return np;
          });
        }
      }
      raf = requestAnimationFrame(tick);
    };
    raf = requestAnimationFrame(tick);
    return () => cancelAnimationFrame(raf);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [story, item, duration, isVideo]);

  // Warm the next image (one ahead only).
  useEffect(() => {
    const n = items[item + 1];
    const m = n ? obj(n, 'media') : null;
    const u = m && str(m, 'type') === 'IMAGE' ? (list(m, 'sources').length ? null : strN(m, 'url')) : null;
    const webp = m ? ((m.sources as Record<string, { width: number; url: string }[]> | undefined)?.webp ?? []) : [];
    const pick = webp.find((x) => x.width >= 720)?.url ?? u;
    if (pick) new Image().src = pick;
  }, [item, items]);

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') close();
      if (e.key === 'ArrowRight') next();
      if (e.key === 'ArrowLeft') prev();
    };
    window.addEventListener('keydown', onKey);
    const o = document.body.style.overflow;
    document.body.style.overflow = 'hidden';
    return () => {
      window.removeEventListener('keydown', onKey);
      document.body.style.overflow = o;
    };
  });

  const link = obj(cur, 'link');
  const href = linkHref(link);
  const products = list(cur, 'products');
  const permalink = strN(cur, 'permalink');
  const caption = strN(cur, 'caption');
  const avatar = obj(obj(st, 'account') ?? {}, 'avatar') ?? obj(st, 'cover');
  const ago = socialAgo(t, strN(cur, 'postedAt'));
  const shop = () => {
    hold(true);
    // openSheet resolves when the sheet closes → resume.
    void openSheet(() => (
      <div className="pb-6">
        <ProductRail items={products} className="md:!px-5" />
      </div>
    ), { title: t('looks.shopThisLook'), wide: true }).then(() => hold(false));
  };
  return (
    <div data-theme="dark" className="fixed inset-0 z-[85] flex items-center justify-center bg-canvas [perspective:1200px]" style={{ animation: 'sw-fade-in 240ms both' }} role="dialog" aria-modal="true" aria-label={storyLabel(t, st)}>
      <div
        key={story}
        className={cn('relative h-full w-full overflow-hidden md:h-[min(92dvh,860px)] md:w-auto md:rounded-md', dir === 'next' && 'sw-cube-next', dir === 'prev' && 'sw-cube-prev', drag > 0 && 'rounded-md')}
        // Swipe down follows the finger and shrinks the story (as in the app); release past 90 px closes.
        style={drag > 0 ? { transform: `translateY(${drag}px) scale(${1 - Math.min(drag / window.innerHeight, 1) * 0.15})` } : { transition: 'transform 200ms var(--sw-ease-atelier)' }}
        onTouchMove={(e) => {
          const s0 = touch.current;
          const t0 = e.touches[0];
          if (!s0 || !t0) return;
          const dy = t0.clientY - s0.y;
          if (dy > 0 && dy > Math.abs(t0.clientX - s0.x)) setDrag(dy);
        }}
        onPointerDown={() => hold(true)}
        onPointerUp={() => hold(false)}
        onPointerLeave={() => paused.current && hold(false)}
        onTouchStart={(e) => (touch.current = { x: e.touches[0]?.clientX ?? 0, y: e.touches[0]?.clientY ?? 0 })}
        onTouchEnd={(e) => {
          const s0 = touch.current;
          const x1 = e.changedTouches[0]?.clientX;
          const y1 = e.changedTouches[0]?.clientY;
          touch.current = null;
          setDrag(0);
          if (!s0 || x1 == null || y1 == null) return;
          const dx = x1 - s0.x;
          const dy = y1 - s0.y;
          if (dy > 90 && Math.abs(dy) > Math.abs(dx)) close();
          else if (Math.abs(dx) > 70 && Math.abs(dx) > Math.abs(dy)) toGroup(dx < 0 ? story + 1 : story - 1);
        }}
      >
        <div className="relative h-full md:aspect-[9/16]">
          <SwImage key={`${story}-${item}`} media={obj(cur, 'media')} aspect={null} rounded="" sizes="(min-width:768px) 480px, 100vw" priority dark />
          {isVideo && (
            <StreamVideo
              key={`v${story}-${item}`}
              ref={video}
              hls={strN(obj(cur, 'media') ?? {}, 'hlsUrl')}
              mp4={strN(obj(cur, 'media'), 'url')}
              low={smallVideo(obj(cur, 'media'))}
              poster={strN(obj(cur, 'media') ?? {}, 'posterUrl')}
              active={!held}
              near
              muted={isMuted}
              className="absolute inset-0 h-full w-full object-cover"
              onBuffering={(b) => {
                setBuffering(b);
                paused.current = b || held;
              }}
              onError={() => next()}
            />
          )}
          {/* One item ahead only: buffer the next video so the tap starts instantly. */}
          {(() => {
            const n = items[item + 1];
            const m = n ? obj(n, 'media') : null;
            return m && str(m, 'type') === 'VIDEO' ? (
              <StreamVideo key={`pre${story}-${item + 1}`} hls={strN(m, 'hlsUrl')} mp4={strN(m, 'url')} poster={strN(m, 'posterUrl')} active={false} near muted className="hidden" />
            ) : null;
          })()}
          <div className="pointer-events-none absolute inset-0" style={{ background: 'linear-gradient(to bottom, rgba(14,14,16,.5), rgba(14,14,16,0) 20%, rgba(14,14,16,0) 60%, rgba(14,14,16,.7))' }} />
          <button type="button" aria-label="Previous" className="absolute inset-y-0 left-0 w-1/3" onClick={prev} />
          <button type="button" aria-label="Next" className="absolute inset-y-0 right-0 w-2/3" onClick={next} />
          <div className={cn('pointer-events-none absolute inset-x-0 top-0 flex flex-col p-4 pt-[calc(env(safe-area-inset-top)+16px)] transition-opacity duration-150', held && 'opacity-0')}>
            <div className="flex gap-1">
              {items.map((_, i) => (
                <span key={i} className="flex flex-1 flex-col">
                  <span className="h-0.5 overflow-hidden" style={{ background: 'rgba(245,242,236,.3)' }}>
                    <span className="block h-full bg-ink" style={{ width: `${(i < item ? 1 : i === item ? progress : 0) * 100}%` }} />
                  </span>
                  {/* The active segment carries a 1 px underline in the source colour. */}
                  <span className="h-px" style={{ background: i === item ? sourceSolid(source) : 'transparent' }} />
                </span>
              ))}
            </div>
            <div className="pointer-events-auto mt-3 flex items-center gap-2">
              <span className="block size-[34px] shrink-0">
                {source === 'editorial' ? (
                  <span className="block h-full w-full overflow-hidden rounded-full"><SwImage media={avatar} aspect={1} rounded="rounded-full" sizes="68px" dark /></span>
                ) : (
                  <SourceRing source={source} seen={false} width={1.5} className="h-full w-full">
                    <span className="block h-full w-full overflow-hidden rounded-full"><SwImage media={avatar} aspect={1} rounded="rounded-full" sizes="68px" dark /></span>
                  </SourceRing>
                )}
              </span>
              <p className={cn('min-w-0 truncate text-ink', source === 'editorial' ? 't-label' : 't-title-s')}>{source === 'editorial' ? str(st, 'title') : storyLabel(t, st)}</p>
              <SourceBadge source={source} size={14} border={false} />
              {ago && <span className="t-caption shrink-0" style={{ color: 'rgba(245,242,236,.75)' }}>{ago}</span>}
              {buffering && isVideo && <ALoader size="xs" color="#F5F2EC" />}
              <span className="flex-1" />
              {isVideo && (
                <button type="button" onClick={() => setStoryMuted(!isMuted)} aria-label={isMuted ? t('looks.unmute') : t('looks.mute')} className="flex size-11 items-center justify-center text-ink">
                  <Icon icon={isMuted ? Ic.volumeX : Ic.volume2} size={22} />
                </button>
              )}
              <button type="button" aria-label={t('common.close')} onClick={close} className="flex size-11 items-center justify-center text-ink">
                <Icon icon={Ic.x} size={22} />
              </button>
            </div>
          </div>
          <div className={cn('absolute inset-x-0 bottom-0 p-4 pb-[calc(env(safe-area-inset-bottom)+24px)] transition-opacity duration-150', held && 'pointer-events-none opacity-0')}>
            {caption && (source === 'editorial' ? <p className="t-display-m text-ink">{caption}</p> : <SocialCaption text={caption} t={t} className="t-body-m text-ink" />)}
            {(products.length > 0 || permalink) && (
              <div className="mt-4 flex items-center" onPointerDown={(e) => e.stopPropagation()}>
                {products.length > 0 && (
                  <button type="button" onClick={shop} className="press">
                    <FrostedPill className="px-4 py-2"><Icon icon={Ic.shoppingBag} size={16} />{t('social.shopCount', { count: products.length })}</FrostedPill>
                  </button>
                )}
                {permalink && (
                  <a href={permalink} target="_blank" rel="noreferrer" className="press ml-auto">
                    <FrostedPill className="px-3 py-2">{t(viewOnKey(source))}<Icon icon={Ic.externalLink} size={14} /></FrostedPill>
                  </a>
                )}
              </div>
            )}
            {href && (
              <div className="mt-5">
                <SwButton
                  label={t('looks.shopThisLook')}
                  icon={Ic.arrowRight}
                  variant="premium"
                  onPress={() => {
                    close();
                    router.push(href);
                  }}
                />
              </div>
            )}
          </div>
        </div>
      </div>
      <button type="button" aria-label="Previous story" onClick={() => toGroup(story - 1)} className="absolute left-6 top-1/2 hidden size-12 -translate-y-1/2 items-center justify-center rounded-full bg-surface text-ink md:flex">
        <Icon icon={Ic.chevronLeft} size={22} />
      </button>
      <button type="button" aria-label="Next story" onClick={() => toGroup(story + 1)} className="absolute right-6 top-1/2 hidden size-12 -translate-y-1/2 items-center justify-center rounded-full bg-surface text-ink md:flex">
        <Icon icon={Ic.chevronRight} size={22} />
      </button>
    </div>
  );
}
