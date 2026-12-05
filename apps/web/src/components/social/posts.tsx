'use client';

import { useEffect, useRef, useState, ViewTransition } from 'react';
import { useInfiniteQuery, useQuery, useQueryClient } from '@tanstack/react-query';
import { ProductRail } from '@/components/product/product-card';
import { AppBar } from '@/components/shell/app-shell';
import { ALoader } from '@/components/ui/aloader';
import { cn } from '@/components/ui/cn';
import { Ic, Icon } from '@/components/ui/icons';
import { EmptyState, LoadError, SectionHeader, Skeleton } from '@/components/ui/kit';
import { PLink } from '@/components/ui/plink';
import { StreamVideo } from '@/components/ui/stream-video';
import { SwImage } from '@/components/ui/sw-image';
import { api } from '@/lib/api';
import { useReducedMotion, useT } from '@/lib/hooks';
import { int, list, obj, str, strN, type Json } from '@/lib/json';
import { useBack } from '@/lib/nav';
import { FrostedPill, SocialCaption, SourceBadge, socialAgo, sourceGradient, sourceOf, viewOnKey } from './social';

/* ================================================================== Home section */

/**
 * Home posts rail (Instagram + Facebook): no heading — each card is framed in its source's colours, like the story
 * rings, so where it came from reads at a glance. Scroll-snap; 78% cards on phones, 3–4 visible on desktop with
 * arrows; the last tile opens every post.
 */
export function PostsSection({ s }: { s: Json }) {
  const t = useT();
  const items = list(s, 'items');
  const showCaption = s.showCaption !== false;
  const ref = useRef<HTMLDivElement>(null);
  const [edge, setEdge] = useState({ start: true, end: false });
  const [focused, setFocused] = useState(0);
  useEffect(() => {
    const el = ref.current;
    if (!el) return;
    const on = () => {
      setEdge({ start: el.scrollLeft < 8, end: el.scrollLeft + el.clientWidth > el.scrollWidth - 8 });
      const w = (el.firstElementChild as HTMLElement | null)?.offsetWidth ?? 1;
      setFocused(Math.round(el.scrollLeft / (w + 12)));
    };
    on();
    el.addEventListener('scroll', on, { passive: true });
    return () => el.removeEventListener('scroll', on);
  }, [items.length]);
  const go = (dir: 1 | -1) => ref.current?.scrollBy({ left: dir * ref.current.clientWidth * 0.8, behavior: 'smooth' });
  if (!items.length) return null;
  return (
    <section aria-label={t('social.posts.title')} className="pt-2">
      <div className="group/rail relative">
        <div ref={ref} className="sw-rail snap-x snap-mandatory gap-3 scroll-px-5 px-5 md:scroll-px-0 md:px-0">
          {items.map((p, i) => (
            <div key={str(p, 'id')} className="w-[min(78vw,340px)] shrink-0 snap-start md:w-[calc((100%-36px)/4)] max-lg:md:w-[calc((100%-24px)/3)]">
              <PostCard post={p} showCaption={showCaption} focused={i === focused} />
            </div>
          ))}
          <div className="w-[min(40vw,160px)] shrink-0 snap-start md:w-[160px]">
            <PLink href="/posts" label={t('social.viewAllPosts')} className="block">
              <span className="flex aspect-[4/5] flex-col items-center justify-center gap-3 rounded-md border border-hairline bg-surface p-3 text-center">
                <span className="flex -space-x-1.5">
                  {(['instagram', 'facebook'] as const).map((src) => <SourceBadge key={src} source={src} size={26} />)}
                </span>
                <span className="t-label-s text-ink">{t('social.viewAllPosts')}</span>
                <Icon icon={Ic.arrowRight} size={18} />
              </span>
            </PLink>
          </div>
        </div>
        {(['prev', 'next'] as const).map((k) => (
          <button
            key={k}
            type="button"
            aria-label={k === 'prev' ? 'Previous' : 'Next'}
            onClick={() => go(k === 'prev' ? -1 : 1)}
            className={cn(
              'absolute top-[calc((100%-80px)/2)] z-20 hidden size-11 -translate-y-1/2 items-center justify-center rounded-full border border-hairline bg-surface shadow-[0_8px_24px_rgba(0,0,0,.12)] transition-opacity duration-200 md:flex',
              k === 'prev' ? '-left-5' : '-right-5',
              (k === 'prev' ? edge.start : edge.end) ? 'pointer-events-none opacity-0' : 'opacity-0 group-hover/rail:opacity-100',
            )}
          >
            <Icon icon={k === 'prev' ? Ic.chevronLeft : Ic.chevronRight} size={20} />
          </button>
        ))}
      </div>
    </section>
  );
}

export function PostCard({ post, showCaption = true, focused = false }: { post: Json; showCaption?: boolean; focused?: boolean }) {
  const t = useT();
  const reduce = useReducedMotion();
  const slides = list(post, 'slides');
  const count = int(post, 'slideCount', slides.length);
  const products = list(post, 'products');
  const caption = strN(post, 'caption');
  const source = sourceOf(post);
  const [hint, setHint] = useState(false);
  const done = useRef(false);
  const press = usePostPress(post);
  // One-shot carousel hint: focused and idle for 2.5 s → cross-fade to slide 2 and back. Off with Reduce Motion.
  useEffect(() => {
    if (!focused || reduce || slides.length < 2 || done.current) return;
    const id = setTimeout(() => {
      done.current = true;
      setHint(true);
      setTimeout(() => setHint(false), 1800);
    }, 2500);
    return () => clearTimeout(id);
  }, [focused, reduce, slides.length]);
  return (
    <div onPointerDownCapture={press.down} onKeyDownCapture={(e) => e.key === 'Enter' && press.down()}>
    <PLink href={`/post/${str(post, 'id')}`} label={[count > 1 ? t('social.carousel', { count }) : '', caption ?? ''].filter(Boolean).join('. ')}>
      {/* The source's colours frame the photo (2 px, like a story ring). */}
      <div className="rounded-[14px] p-[2px]" style={{ background: source === 'editorial' ? 'var(--sw-hairline)' : sourceGradient(source) }}>
      <div className="relative overflow-hidden rounded-[12px] bg-canvas">
        {/* Only the pressed card carries the shared name: its photo morphs into the viewer's first slide. */}
        <ViewTransition name={press.morph ? `post-${str(post, 'id')}` : undefined} share="auto" default="none">
          <SwImage media={slides[0] ?? null} aspect={4 / 5} rounded="" sizes="(min-width:768px) 25vw, 78vw" />
        </ViewTransition>
        {hint && slides[1] && (
          <div className="sw-post-hint absolute inset-0">
            <SwImage media={slides[1]} aspect={4 / 5} rounded="" sizes="(min-width:768px) 25vw, 78vw" />
          </div>
        )}
        {count > 1 && <FrostedPill className="absolute left-2 top-2">{t('social.slideOf', { index: hint ? 2 : 1, count })}</FrostedPill>}
        <SourceBadge source={source} className="absolute right-2 top-2" />
      </div>
      </div>
      {showCaption && caption && <SocialCaption text={caption} lines={2} expandable={false} t={t} className="t-body-s mt-3 text-ink" />}
      <div className="mt-2 flex items-center">
        <span className="t-caption text-muted">{socialAgo(t, strN(post, 'postedAt'))}</span>
        {products.length > 0 && <span className="t-label-s ml-auto rounded-full border border-accent normal-case px-2 py-0.5 text-ink">{t('social.shop', { count: products.length })}</span>}
      </div>
    </PLink>
    </div>
  );
}

/**
 * Finger down on a post: mark it for the photo morph, seed the viewer with what the card already has (it paints
 * at once) and fetch the full post (products, "more") before the finger lifts — as the app does.
 */
function usePostPress(post: Json) {
  const qc = useQueryClient();
  const [morph, setMorph] = useState(false);
  const id = str(post, 'id');
  const down = () => {
    setMorph(true);
    if (!qc.getQueryData(['post', id])) qc.setQueryData(['post', id], post);
    void qc.prefetchQuery({ queryKey: ['post', id], queryFn: () => api.get<Json>(`/social/posts/${id}`), staleTime: 0 });
  };
  return { morph, down };
}

/* ================================================================== post viewer */

export function PostScreen({ id, initial }: { id: string; initial?: Json | null }) {
  const t = useT();
  const back = useBack('/');
  const q = useQuery({ queryKey: ['post', id], queryFn: () => api.get<Json>(`/social/posts/${id}`), initialData: initial ?? undefined });
  const p = q.data;
  const touch = useRef<{ x: number; y: number } | null>(null);
  if (!p) {
    return (
      <main className="min-h-dvh">
        <div className="sw-container">
          <AppBar onBack={back} title="" />
          {q.isPending ? (
            <div className="flex justify-center py-24"><ALoader size="md" /></div>
          ) : (q.error as { status?: number } | null)?.status === 404 ? (
            <EmptyState icon={Ic.image} title={t('social.post.notFound')} />
          ) : (
            <LoadError error={q.error} onRetry={() => void q.refetch()} />
          )}
        </div>
      </main>
    );
  }
  const source = sourceOf(p);
  const handle = strN(obj(p, 'account') ?? {}, 'handle');
  const who = source === 'facebook' ? (strN(obj(p, 'account') ?? {}, 'name') ?? t('social.facebook')) : handle ? `@${handle}` : t('social.instagram');
  const permalink = strN(p, 'permalink');
  const products = list(p, 'products');
  const more = list(p, 'more');
  return (
    <main
      className="min-h-dvh pb-16"
      // Swipe down from the top of the page closes the viewer (as in the app).
      onTouchStart={(e) => (touch.current = window.scrollY < 4 ? { x: e.touches[0]?.clientX ?? 0, y: e.touches[0]?.clientY ?? 0 } : null)}
      onTouchEnd={(e) => {
        const s0 = touch.current;
        touch.current = null;
        const x = e.changedTouches[0]?.clientX ?? 0;
        const y = e.changedTouches[0]?.clientY ?? 0;
        if (s0 && y - s0.y > 110 && Math.abs(y - s0.y) > 2 * Math.abs(x - s0.x)) void back();
      }}
    >
      <div className="sw-container max-w-[960px]">
        <AppBar
          onBack={back}
          titleClass="t-title-s"
          title={
            <span className="flex items-center gap-2">
              <SourceBadge source={source} size={18} border={false} />
              <span className="truncate">{who}</span>
              <span className="t-caption text-muted">{socialAgo(t, strN(p, 'postedAt'))}</span>
            </span>
          }
          actions={permalink ? <a href={permalink} target="_blank" rel="noreferrer" className="t-label-s link-accent px-3 py-3 text-ink">{t(viewOnKey(source))}</a> : undefined}
        />
        <div className="md:grid md:grid-cols-[1.1fr_1fr] md:gap-10 md:pt-6">
          <Slides post={p} />
          <div>
            {strN(p, 'caption') && <SocialCaption text={str(p, 'caption')} lines={4} t={t} className="t-body-m px-5 pt-5 text-ink md:px-0 md:pt-0" />}
            {products.length > 0 && (
              <section>
                <SectionHeader title={t('social.inThisPost')} />
                <ProductRail items={products} />
              </section>
            )}
          </div>
        </div>
        {more.length > 0 && (
          <section>
            <SectionHeader title={t('social.moreFromSocial')} viewAllHref="/posts" />
            <div className="px-5 md:px-0"><PostsGrid items={more} replace /></div>
          </section>
        )}
      </div>
    </main>
  );
}

function Slides({ post }: { post: Json }) {
  const t = useT();
  const slides = list(post, 'slides');
  const ref = useRef<HTMLDivElement>(null);
  const [index, setIndex] = useState(0);
  const first = slides[0];
  const ratio = first && Number(first.width) > 0 && Number(first.height) > 0 ? Math.min(1, Math.max(4 / 5, Number(first.width) / Number(first.height))) : 4 / 5;
  useEffect(() => {
    const el = ref.current;
    if (!el) return;
    const on = () => setIndex(Math.round(el.scrollLeft / Math.max(1, el.clientWidth)));
    el.addEventListener('scroll', on, { passive: true });
    return () => el.removeEventListener('scroll', on);
  }, []);
  return (
    <div>
      <div ref={ref} className="scrollbar-none flex snap-x snap-mandatory overflow-x-auto md:rounded-md" style={{ aspectRatio: String(ratio) }}>
        {slides.map((m, i) => (
          <div key={i} className="relative h-full w-full shrink-0 snap-center" aria-label={slides.length > 1 ? t('social.slides', { index: i + 1, count: slides.length }) : undefined}>
            {str(m, 'type') === 'VIDEO' ? (
              <VideoSlide media={m} active={i === index} />
            ) : i === 0 ? (
              <ViewTransition name={`post-${str(post, 'id')}`} share="auto" default="none">
                <ZoomSlide media={m} priority />
              </ViewTransition>
            ) : (
              <ZoomSlide media={m} />
            )}
          </div>
        ))}
      </div>
      {slides.length > 1 && (
        <div className="mt-3 flex justify-center gap-1.5">
          {slides.map((_, i) => <span key={i} className={cn('size-1.5 rounded-full transition-colors', i === index ? 'bg-ink' : 'bg-hairline')} />)}
        </div>
      )}
    </div>
  );
}

/** Double-tap (or double-click) zooms 2× at that point and back; pinch uses the browser's own zoom. */
function ZoomSlide({ media, priority }: { media: Json; priority?: boolean }) {
  const [zoom, setZoom] = useState<{ x: number; y: number } | null>(null);
  const reduce = useReducedMotion();
  return (
    <div
      className="h-full w-full overflow-hidden"
      onDoubleClick={(e) => {
        const r = e.currentTarget.getBoundingClientRect();
        setZoom(zoom ? null : { x: ((e.clientX - r.left) / r.width) * 100, y: ((e.clientY - r.top) / r.height) * 100 });
      }}
    >
      <div className="h-full w-full" style={{ transform: zoom ? 'scale(2)' : 'none', transformOrigin: zoom ? `${zoom.x}% ${zoom.y}%` : 'center', transition: reduce ? 'none' : 'transform 240ms var(--sw-ease-atelier)' }}>
        <SwImage media={media} aspect={null} rounded="" sizes="(min-width:768px) 520px, 100vw" priority={priority} />
      </div>
    </div>
  );
}

function VideoSlide({ media, active }: { media: Json; active: boolean }) {
  const t = useT();
  const [muted, setMuted] = useState(true);
  return (
    <button type="button" className="absolute inset-0" onClick={() => setMuted(!muted)} aria-label={muted ? t('looks.unmute') : t('looks.mute')}>
      <SwImage media={media} aspect={null} rounded="" sizes="100vw" />
      <StreamVideo hls={strN(media, 'hlsUrl')} mp4={strN(media, 'url')} poster={strN(media, 'posterUrl')} active={active} near muted={muted} className="absolute inset-0 h-full w-full object-cover" />
      <FrostedPill className="absolute bottom-3 right-3 p-2"><Icon icon={muted ? Ic.volumeX : Ic.volume2} size={16} /></FrostedPill>
    </button>
  );
}

/* ================================================================== posts grid */

/** Profile-style 3-column grid. `replace`: from inside a viewer, open in place instead of stacking viewers. */
export function PostsGrid({ items, replace }: { items: Json[]; replace?: boolean }) {
  return (
    <div className="grid grid-cols-3 gap-0.5 md:gap-1">
      {items.map((p) => <GridTile key={str(p, 'id')} post={p} replace={replace} />)}
    </div>
  );
}

function GridTile({ post: p, replace }: { post: Json; replace?: boolean }) {
  const t = useT();
  const press = usePostPress(p);
  const slides = list(p, 'slides');
  const count = int(p, 'slideCount', slides.length);
  return (
    <div onPointerDownCapture={press.down}>
      <PLink href={`/post/${str(p, 'id')}`} replace={replace} label={[count > 1 ? t('social.carousel', { count }) : '', str(p, 'caption')].filter(Boolean).join('. ')}>
        <ViewTransition name={press.morph ? `post-${str(p, 'id')}` : undefined} share="auto" default="none">
          <SwImage media={slides[0] ?? null} aspect={1} rounded="" sizes="(min-width:768px) 320px, 33vw" />
        </ViewTransition>
        {count > 1 && <span className="absolute right-2 top-2 text-[#F5F2EC] drop-shadow"><Icon icon={Ic.copy} size={16} /></span>}
        <SourceBadge source={sourceOf(p)} size={16} className="absolute bottom-2 left-2" />
      </PLink>
    </div>
  );
}

export function PostsScreen() {
  const t = useT();
  const back = useBack('/');
  const q = useInfiniteQuery({
    queryKey: ['social-posts'],
    initialPageParam: null as string | null,
    queryFn: ({ pageParam }) => api.get<Json>('/social/posts', pageParam ? { cursor: pageParam } : undefined),
    getNextPageParam: (last) => strN(last, 'nextCursor'),
  });
  const items = (q.data?.pages ?? []).flatMap((p) => list(p, 'items'));
  const sources = [...new Set(items.map((p) => sourceOf(p)).filter((x) => x !== 'editorial'))];
  const sentinel = useRef<HTMLDivElement>(null);
  useEffect(() => {
    const el = sentinel.current;
    if (!el) return;
    const io = new IntersectionObserver((e) => e[0]?.isIntersecting && q.hasNextPage && !q.isFetchingNextPage && void q.fetchNextPage(), { rootMargin: '600px' });
    io.observe(el);
    return () => io.disconnect();
  }, [q]);
  return (
    <main className="min-h-dvh pb-16">
      <div className="sw-container max-w-[960px]">
        <AppBar onBack={back} title={<span className="flex items-center gap-2"><span className="flex -space-x-1">{(sources.length ? sources : ['instagram' as const]).map((src) => <SourceBadge key={src} source={src} size={18} />)}</span>{t('social.posts.title')}</span>} />
        {q.isPending ? (
          <div className="grid grid-cols-3 gap-0.5 md:gap-1">{Array.from({ length: 12 }, (_, i) => <Skeleton key={i} aspect={1} r={0} />)}</div>
        ) : q.isError && !items.length ? (
          <LoadError error={q.error} onRetry={() => void q.refetch()} />
        ) : !items.length ? (
          <EmptyState icon={Ic.image} title={t('social.posts.empty')} />
        ) : (
          <PostsGrid items={items} />
        )}
        <div ref={sentinel} className="flex justify-center py-6">{q.isFetchingNextPage && <ALoader size="sm" />}</div>
      </div>
    </main>
  );
}
