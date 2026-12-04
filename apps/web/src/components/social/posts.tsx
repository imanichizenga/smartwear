'use client';

import { useEffect, useRef, useState } from 'react';
import { useInfiniteQuery, useQuery } from '@tanstack/react-query';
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
import { FrostedPill, SocialCaption, SourceBadge, socialAgo } from './social';

/* ================================================================== Home section */

/** Home → "From our Instagram": scroll-snap rail; 78% cards on phones, 3–4 visible on desktop with arrows. */
export function PostsSection({ s }: { s: Json }) {
  const t = useT();
  const items = list(s, 'items');
  const handle = strN(obj(s, 'account') ?? {}, 'handle') ?? strN(obj(items[0] ?? {}, 'account') ?? {}, 'handle');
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
    <section>
      <SectionHeader title={strN(s, 'title') ?? t('social.posts.title')} viewAllHref="/posts" />
      {handle && (
        <p className="t-caption -mt-2 mb-4 flex items-center gap-2 px-5 text-muted md:px-0">
          <SourceBadge source="instagram" size={14} border={false} />
          {t('social.handleSource', { handle })}
        </p>
      )}
      <div className="group/rail relative">
        <div ref={ref} className="sw-rail snap-x snap-mandatory gap-3 scroll-px-5 px-5 md:scroll-px-0 md:px-0">
          {items.map((p, i) => (
            <div key={str(p, 'id')} className="w-[min(78vw,340px)] shrink-0 snap-start md:w-[calc((100%-36px)/4)] max-lg:md:w-[calc((100%-24px)/3)]">
              <PostCard post={p} showCaption={showCaption} focused={i === focused} />
            </div>
          ))}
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
  const [hint, setHint] = useState(false);
  const done = useRef(false);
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
    <PLink href={`/post/${str(post, 'id')}`} label={[count > 1 ? t('social.carousel', { count }) : '', caption ?? ''].filter(Boolean).join('. ')}>
      <div className="relative overflow-hidden rounded-md">
        <SwImage media={slides[0] ?? null} aspect={4 / 5} rounded="" sizes="(min-width:768px) 25vw, 78vw" />
        {hint && slides[1] && (
          <div className="sw-post-hint absolute inset-0">
            <SwImage media={slides[1]} aspect={4 / 5} rounded="" sizes="(min-width:768px) 25vw, 78vw" />
          </div>
        )}
        {count > 1 && <FrostedPill className="absolute left-2 top-2">{t('social.slideOf', { index: hint ? 2 : 1, count })}</FrostedPill>}
        <SourceBadge source="instagram" className="absolute right-2 top-2" />
      </div>
      {showCaption && caption && <SocialCaption text={caption} lines={2} expandable={false} t={t} className="t-body-s mt-3 text-ink" />}
      <div className="mt-2 flex items-center">
        <span className="t-caption text-muted">{socialAgo(t, strN(post, 'postedAt'))}</span>
        {products.length > 0 && <span className="t-label-s ml-auto rounded-full border border-accent px-2 py-0.5 text-ink">{t('social.shop', { count: products.length })}</span>}
      </div>
    </PLink>
  );
}

/* ================================================================== post viewer */

export function PostScreen({ id, initial }: { id: string; initial?: Json | null }) {
  const t = useT();
  const back = useBack('/');
  const q = useQuery({ queryKey: ['post', id], queryFn: () => api.get<Json>(`/social/posts/${id}`), initialData: initial ?? undefined });
  const p = q.data;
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
  const handle = strN(obj(p, 'account') ?? {}, 'handle');
  const permalink = strN(p, 'permalink');
  const products = list(p, 'products');
  const more = list(p, 'more');
  return (
    <main className="min-h-dvh pb-16">
      <div className="sw-container max-w-[960px]">
        <AppBar
          onBack={back}
          titleClass="t-title-s"
          title={
            <span className="flex items-center gap-2">
              <SourceBadge source="instagram" size={18} border={false} />
              <span className="truncate">{handle ? `@${handle}` : t('social.instagram')}</span>
              <span className="t-caption text-muted">{socialAgo(t, strN(p, 'postedAt'))}</span>
            </span>
          }
          actions={permalink ? <a href={permalink} target="_blank" rel="noreferrer" className="t-label-s link-accent px-3 py-3 text-ink">{t('social.viewOnInstagram')}</a> : undefined}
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
            <SectionHeader title={t('social.moreFromInstagram')} viewAllHref="/posts" />
            <div className="px-5 md:px-0"><PostsGrid items={more} /></div>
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
            {str(m, 'type') === 'VIDEO' ? <VideoSlide media={m} active={i === index} /> : <SwImage media={m} aspect={null} rounded="" sizes="(min-width:768px) 520px, 100vw" priority={i === 0} />}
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

export function PostsGrid({ items }: { items: Json[] }) {
  const t = useT();
  return (
    <div className="grid grid-cols-3 gap-0.5 md:gap-1">
      {items.map((p) => {
        const slides = list(p, 'slides');
        const count = int(p, 'slideCount', slides.length);
        return (
          <PLink key={str(p, 'id')} href={`/post/${str(p, 'id')}`} label={[count > 1 ? t('social.carousel', { count }) : '', str(p, 'caption')].filter(Boolean).join('. ')}>
            <SwImage media={slides[0] ?? null} aspect={1} rounded="" sizes="(min-width:768px) 320px, 33vw" />
            {count > 1 && <span className="absolute right-2 top-2 text-[#F5F2EC] drop-shadow"><Icon icon={Ic.copy} size={16} /></span>}
          </PLink>
        );
      })}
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
  const handle = strN(obj(q.data?.pages[0] ?? {}, 'account') ?? {}, 'handle');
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
        <AppBar onBack={back} title={<span className="flex items-center gap-2"><SourceBadge source="instagram" size={18} border={false} />{handle ? `@${handle}` : t('social.posts.title')}</span>} />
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
