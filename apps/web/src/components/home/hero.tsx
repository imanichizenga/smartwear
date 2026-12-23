'use client';

import { useEffect, useRef, useState, type CSSProperties, type PointerEvent as RPointerEvent } from 'react';
import { cn } from '@/components/ui/cn';
import { Ic, Icon } from '@/components/ui/icons';
import { PLink } from '@/components/ui/plink';
import { StreamVideo } from '../ui/stream-video';
import { SwImage } from '@/components/ui/sw-image';
import { useReducedMotion, useT } from '@/lib/hooks';
import { obj, str, strN, type Json } from '@/lib/json';
import { linkHref } from '@/lib/nav';

/** Gap between slides while one is dragged across (the neighbour is fully off-screen at rest). */
const GAP = 24;
const SLIDE_MS = 650;
const PEEK_KEY = 'sw.heroPeeked';

/**
 * Home hero: one full-width slide at a time, looping (last → first slides on, never rewinds through the others).
 * Phones/tablets 4:5, desktop 16:7 (≤ 560px) with frosted ← → on hover/focus. Segmented progress bars fill over
 * the admin's autoAdvanceMs; the active photo zooms slowly (Ken Burns) and its type staggers in once it settles.
 * Auto-advance pauses while a pointer is down or hovering, when the hero is off-screen, the tab is hidden, or under
 * Reduce Motion (which also swaps slides with a plain cross-fade, no zoom).
 */
export function Hero({ items, autoAdvance }: { items: Json[]; autoAdvance: number }) {
  const t = useT();
  const n = items.length;
  // Two slides loop as four, so "next" always arrives from the right and "previous" from the left.
  const slides = n === 2 ? [...items, ...items] : items;
  const vn = slides.length;
  const reduce = useReducedMotion();
  const root = useRef<HTMLDivElement>(null);
  const [index, setIndex] = useState(0);
  const [settled, setSettled] = useState(0);
  const [visit, setVisit] = useState(0);
  const [dx, setDx] = useState(0);
  const [width, setWidth] = useState(1);
  const [dragging, setDragging] = useState(false);
  const [held, setHeld] = useState(false);
  const [stopped, setStopped] = useState<boolean | null>(null);
  const [hover, setHover] = useState(false);
  const [onScreen, setOnScreen] = useState(true);
  const [hidden, setHidden] = useState(false);
  const [peek, setPeek] = useState(false);
  const drag = useRef<{ x: number; y: number; id: number; axis: 'x' | 'y' | null; moved: boolean } | null>(null);
  const [prevIndex, setPrevIndex] = useState(0);

  const go = (to: number) => {
    const next = ((to % vn) + vn) % vn;
    if (next === index) return;
    setPrevIndex(index);
    setVisit((v) => v + 1);
    setIndex(next);
  };
  /** A progress bar → the nearest copy of that slide (only differs when two slides are doubled). */
  const goBar = (i: number) => {
    if (vn === n) return go(i);
    const a = i;
    const b = i + n;
    const dist = (x: number) => Math.min((x - index + vn) % vn, (index - x + vn) % vn);
    go(dist(a) <= dist(b) ? a : b);
  };

  // The type staggers in once the slide has settled (after the slide transition).
  useEffect(() => {
    const id = setTimeout(() => setSettled(index), reduce ? 0 : SLIDE_MS);
    return () => clearTimeout(id);
  }, [index, reduce]);

  useEffect(() => {
    const el = root.current;
    if (!el) return;
    const ro = typeof ResizeObserver === 'undefined' ? null : new ResizeObserver(() => setWidth(el.clientWidth || 1));
    ro?.observe(el);
    setWidth(el.clientWidth || 1);
    const io = typeof IntersectionObserver === 'undefined' ? null : new IntersectionObserver(([e]) => setOnScreen(e.isIntersecting && e.intersectionRatio > 0.25), { threshold: [0, 0.25, 0.5] });
    io?.observe(el);
    const vis = () => setHidden(document.hidden);
    vis();
    document.addEventListener('visibilitychange', vis);
    return () => {
      ro?.disconnect();
      io?.disconnect();
      document.removeEventListener('visibilitychange', vis);
    };
  }, []);

  // Swipe hint: the first time Home shows, the slide nudges left 24px and back once (never under Reduce Motion).
  useEffect(() => {
    if (n < 2 || reduce) return;
    try {
      if (localStorage.getItem(PEEK_KEY)) return;
      localStorage.setItem(PEEK_KEY, '1');
    } catch {
      return;
    }
    const a = setTimeout(() => setPeek(true), 900);
    const b = setTimeout(() => setPeek(false), 900 + 300);
    return () => {
      clearTimeout(a);
      clearTimeout(b);
    };
  }, [n, reduce]);

  const auto = autoAdvance > 0 && n > 1;
  const video = obj(slides[index], 'media')?.type === 'VIDEO';
  const motionOff = stopped ?? reduce;
  const visible = onScreen && !hidden;
  const paused = !auto || motionOff || held || dragging || (!video && hover) || !visible;

  const onPointerDown = (e: RPointerEvent) => {
    if (n < 2 || (e.pointerType === 'mouse' && e.button !== 0)) return;
    drag.current = { x: e.clientX, y: e.clientY, id: e.pointerId, axis: null, moved: false };
    setHeld(true);
  };
  const onPointerMove = (e: RPointerEvent) => {
    const d = drag.current;
    if (!d || d.id !== e.pointerId) return;
    const mx = e.clientX - d.x;
    const my = e.clientY - d.y;
    if (!d.axis && Math.hypot(mx, my) > 6) d.axis = Math.abs(mx) > Math.abs(my) ? 'x' : 'y';
    if (d.axis !== 'x') return;
    if (!d.moved) {
      d.moved = true;
      (e.currentTarget as HTMLElement).setPointerCapture?.(e.pointerId);
      setDragging(true);
    }
    setDx(mx);
  };
  const onPointerUp = (e: RPointerEvent) => {
    const d = drag.current;
    drag.current = null;
    setHeld(false);
    if (!d || !d.moved) return;
    const mx = e.clientX - d.x;
    setDragging(false);
    setDx(0);
    if (Math.abs(mx) > Math.min(80, width * 0.18)) go(index + (mx < 0 ? 1 : -1));
    // Swallow the click that ends a drag so the slide's link doesn't open.
    const el = root.current;
    const swallow = (ev: Event) => {
      ev.preventDefault();
      ev.stopPropagation();
    };
    el?.addEventListener('click', swallow, { capture: true, once: true });
    setTimeout(() => el?.removeEventListener('click', swallow, { capture: true }), 0);
  };

  // Where a slide sits relative to the active one: 0 here, ±1 neighbours, 2 parked out of sight.
  const relOf = (i: number, at: number) => {
    if (vn === 1) return 0;
    const r = (i - at + vn) % vn;
    return r === 0 ? 0 : r === 1 ? 1 : r === vn - 1 ? -1 : 2;
  };
  const bar = index % n;
  const shift = peek ? -24 : 0;

  return (
    <section
      ref={root}
      aria-roledescription="carousel"
      aria-label={t('home.featured')}
      className="group/hero relative overflow-x-clip pt-6 md:pt-8"
      onMouseEnter={() => setHover(true)}
      onMouseLeave={() => setHover(false)}
      onKeyDown={(e) => {
        if (e.key === 'ArrowRight') go(index + 1);
        else if (e.key === 'ArrowLeft') go(index - 1);
      }}
    >
      <div className="px-5 md:px-0">
        <div
          data-hero-viewport
          className={cn('relative max-h-[78svh] w-full touch-pan-y select-none lg:aspect-[16/7] lg:max-h-[560px] lg:overflow-hidden lg:rounded-xs',
            items.every((item) => obj(item, 'media')?.type === 'VIDEO') ? 'aspect-[2/3] md:aspect-[16/10]' : 'aspect-[4/5]')}
          onPointerDown={onPointerDown}
          onPointerMove={onPointerMove}
          onPointerUp={onPointerUp}
          onPointerCancel={onPointerUp}
        >
          {slides.map((b, i) => {
            const rel = relOf(i, index);
            // A slide changing sides (parked → the other neighbour) moves without a transition, out of sight.
            const jump = Math.abs(relOf(i, prevIndex) - rel) > 1;
            const active = i === index;
            const style: CSSProperties = reduce
              ? { opacity: rel === 0 ? 1 : 0, transform: rel === 0 ? `translateX(${dx}px)` : undefined, transition: dragging ? 'none' : 'opacity 150ms var(--sw-ease-atelier)', zIndex: rel === 0 ? 1 : 0, visibility: rel === 2 ? 'hidden' : undefined }
              : {
                  transform: `translateX(calc(${rel} * (100% + ${GAP}px) + ${dx + shift}px))`,
                  transition: dragging || jump ? 'none' : `transform ${peek ? 300 : SLIDE_MS}ms var(--sw-ease-atelier)`,
                  visibility: rel === 2 ? 'hidden' : undefined,
                };
            const href = linkHref(obj(b, 'link'), str(b, 'title')) ?? '#';
            return (
              <div
                key={`${str(b, 'id') || 'b'}-${i}`}
                role="group"
                aria-roledescription="slide"
                aria-label={`${(i % n) + 1} / ${n}`}
                aria-hidden={!active || undefined}
                inert={!active || undefined}
                data-hero-slide={i % n}
                data-active={active || undefined}
                className="absolute inset-0"
                style={style}
              >
                <PLink href={href} label={str(b, 'title')} className="block h-full" scale={!dragging}>
                  {obj(b, 'media')?.type === 'VIDEO' && (
                    <HeroFilm
                      media={obj(b, 'media')!}
                      photo={obj(b, 'photo')}
                      selected={active}
                      reduce={reduce}
                      active={active && visible && !motionOff}
                      near={visible && !motionOff && rel === 1}
                    />
                  )}
                  <HeroCard
                    banner={b}
                    priority={i === 0}
                    live={i === settled && active && !dragging}
                    zoomKey={active ? visit : -1}
                    zoom={!reduce}
                    zoomMs={auto ? autoAdvance : 7000}
                    playing={active && !(paused && auto)}
                    parallax={reduce ? 0 : rel + dx / width}
                    reduce={reduce}
                  />
                </PLink>
              </div>
            );
          })}
          {video && (
            <button
              type="button"
              aria-label={t(motionOff ? 'rapp.replay.play' : 'rapp.replay.pause')}
              className="absolute right-4 top-4 z-10 grid size-11 place-items-center rounded-full border border-[#ffffff66] bg-[#00000088] text-[#ffffff] backdrop-blur-md"
              onClick={() => setStopped(!motionOff)}
            >
              <Icon icon={motionOff ? Ic.play : Ic.pause} size={18} />
            </button>
          )}
          {n > 1 &&
            (['prev', 'next'] as const).map((k) => (
              <button
                key={k}
                type="button"
                aria-label={k === 'prev' ? t('common.previous') : t('common.next')}
                onClick={() => go(index + (k === 'prev' ? -1 : 1))}
                className={cn(
                  'absolute top-1/2 z-10 hidden size-11 -translate-y-1/2 items-center justify-center rounded-full border border-hairline text-ink shadow-[0_8px_24px_rgba(0,0,0,.12)] backdrop-blur-md transition-opacity duration-200 lg:flex',
                  'bg-[color-mix(in_srgb,var(--sw-surface)_78%,transparent)] opacity-0 focus-visible:opacity-100 group-focus-within/hero:opacity-100 group-hover/hero:opacity-100',
                  k === 'prev' ? 'left-5' : 'right-5',
                )}
              >
                <Icon icon={k === 'prev' ? Ic.chevronLeft : Ic.chevronRight} size={20} />
              </button>
            ))}
        </div>
      </div>
      {n > 1 && (
        <div className="mx-auto mt-4 flex w-full max-w-[200px] gap-1 px-5 md:px-0" role="tablist" aria-label={t('home.featured')}>
          {items.map((b, i) => {
            const state = i === bar ? 'active' : i < bar ? 'done' : 'todo';
            return (
              <button key={i} type="button" role="tab" aria-selected={i === bar} aria-label={`${i + 1} / ${n} · ${str(b, 'title')}`} onClick={() => goBar(i)} className="flex h-4 flex-1 items-center" data-hero-bar={i}>
                <span className="relative block h-0.5 w-full overflow-hidden bg-hairline">
                  <span
                    key={state === 'active' ? `on-${visit}` : state}
                    className="absolute inset-y-0 left-0 w-full origin-left bg-ink"
                    data-fill={state}
                    onAnimationEnd={state === 'active' ? () => go(index + 1) : undefined}
                    style={
                      state === 'active' && auto && (!reduce || stopped === false)
                        ? { animation: `sw-hero-fill ${autoAdvance}ms linear both`, animationPlayState: paused ? 'paused' : 'running' }
                        : { transform: state === 'todo' ? 'scaleX(0)' : 'none' }
                    }
                  />
                </span>
              </button>
            );
          })}
        </div>
      )}
    </section>
  );
}

// One short progressive rendition avoids the manifest round trips on a timed slide.
function HeroFilm({ media, photo, active, near, selected, reduce }: {
  media: Json; photo: Json | null; active: boolean; near: boolean; selected: boolean; reduce: boolean;
}) {
  const [started, setStarted] = useState(false);
  return (
    <div aria-hidden className="pointer-events-none absolute inset-0 overflow-hidden rounded-xs bg-[#101826]">
      <div className="absolute -inset-10 hidden opacity-60 blur-2xl md:block">
        <SwImage media={media} aspect={null} alt="" />
      </div>
      <div className="absolute inset-0 md:bg-gradient-to-r md:from-[#080e19] md:to-transparent" />
      <StreamVideo
        mp4={strN(media, 'url')}
        poster={strN(media, 'posterUrl')}
        active={active}
        near={near || selected}
        muted
        onPlaying={() => setStarted(true)}
        onEmpty={() => setStarted(false)}
        className={cn('absolute inset-0 h-full w-full object-cover md:w-auto md:aspect-[9/16] md:shadow-2xl',
          photo ? 'md:left-[45%]' : 'md:left-[70%] md:-translate-x-1/2')}
      />
      {photo && (
        <div className={cn('absolute inset-0 overflow-hidden md:left-[70%] md:border-l-4 md:border-[#101826] md:opacity-100',
          started && 'max-md:opacity-0', !reduce && 'transition-opacity duration-700 delay-1000')}>
          <div className={cn('h-full w-full', !reduce && 'transition-transform duration-[1400ms] ease-out', !reduce && !selected && 'scale-110')}>
            <SwImage media={photo} aspect={null} sizes="(min-width:768px) 32vw, 100vw" priority={selected} alt="" />
          </div>
        </div>
      )}
    </div>
  );
}

/** Editorial banner: the photograph stays clean; the type sits on a soft scrim at the foot. */
function HeroCard({ banner: b, priority, live, zoomKey, zoom, zoomMs, playing, parallax, reduce }: { banner: Json; priority?: boolean; live: boolean; zoomKey: number; zoom: boolean; zoomMs: number; playing: boolean; parallax: number; reduce: boolean }) {
  // The zoom restarts each time the slide becomes active and holds its scale while it slides away.
  const [kb, setKb] = useState(zoomKey);
  if (zoomKey >= 0 && zoomKey !== kb) setKb(zoomKey);
  const film = obj(b, 'media')?.type === 'VIDEO';
  const lines = [
    strN(b, 'eyebrow') && <p key="e" className="t-label text-accent">{str(b, 'eyebrow')}</p>,
    <h2 key="t" className="t-display-l mt-2 text-ink md:text-[44px] md:leading-[50px] lg:text-[52px] lg:leading-[58px]">{str(b, 'title')}</h2>,
    strN(b, 'subtitle') && (
      <p key="s" className="t-body-s mt-2 md:t-body-m" style={{ color: 'rgba(245,242,236,.82)' }}>
        {str(b, 'subtitle')}
      </p>
    ),
    strN(b, 'ctaLabel') && (
      <p key="c" className={cn('t-label mt-4 flex items-center gap-2 text-ink', film && 'w-fit rounded-full bg-[#faf7f0] px-5 py-3 text-[#101826]!')}>
        {str(b, 'ctaLabel')}
        <Icon icon={Ic.arrowRight} size={16} />
      </p>
    ),
  ].filter(Boolean);
  return (
    <div data-theme="dark" className="relative h-full overflow-hidden rounded-xs">
      {!film && <>
      <div className="absolute inset-[-6%]" style={{ transform: `translateX(${Math.max(-1, Math.min(1, parallax)) * -36}px)` }}>
        <div className="h-full w-full" key={kb} data-kenburns={zoom || undefined} style={zoom ? { animation: `sw-kenburns ${zoomMs}ms linear both`, animationPlayState: playing ? 'running' : 'paused' } : undefined}>
          <SwImage media={obj(b, 'media')} aspect={null} rounded="" sizes="(min-width:1440px) 1240px, 100vw" priority={priority} alt={str(b, 'title')} />
        </div>
      </div>
      <div className="absolute inset-0" style={{ background: 'linear-gradient(to bottom, rgba(14,14,16,0) 45%, rgba(14,14,16,.72))' }} />
      </>}
      {film && <div className="absolute inset-0 md:hidden" style={{background: 'linear-gradient(0deg, #060912ec, transparent 56%)'}} />}
      <div className={cn('absolute inset-x-5 bottom-6', film ? 'md:left-[7%] md:bottom-1/2 md:max-w-[35%] md:translate-y-1/2' : 'md:inset-x-10 md:bottom-10 lg:max-w-[60%]')} data-hero-text data-live={live || undefined}>
        {lines.map((el, i) => (
          <div
            key={i}
            className={cn(live ? (reduce ? '' : 'sw-hero-in') : 'sw-hero-out')}
            style={{ '--i': i } as CSSProperties}
          >
            {el}
          </div>
        ))}
      </div>
    </div>
  );
}
