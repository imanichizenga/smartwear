'use client';

import { useEffect, useMemo, useRef, useState, useSyncExternalStore } from 'react';
import { useSearchParams } from 'next/navigation';
import { useInfiniteQuery } from '@tanstack/react-query';
import { ProductCard, ProductRail } from '@/components/product/product-card';
import { ALoader } from '@/components/ui/aloader';
import { PendingSwap, SwButton } from '@/components/ui/button';
import { Ic, Icon } from '@/components/ui/icons';
import { EmptyState, HeartIcon, LoadError, Skeleton, SkeletonAvatar, SkeletonLine, SkeletonLoader } from '@/components/ui/kit';
import { openSheet, toast } from '@/components/ui/overlay';
import { StreamVideo } from '@/components/ui/stream-video';
import { SwImage } from '@/components/ui/sw-image';
import { FrostedPill, SourceBadge, socialAgo, sourceOf, viewOnKey } from '@/components/social/social';
import { api } from '@/lib/api';
import { usePending, useT } from '@/lib/hooks';
import { useBrand } from '@/lib/brand';
import { flag, int, list, num, obj, str, strN, type Json } from '@/lib/json';
import { useAppNav } from '@/lib/nav';

/* one mute switch for the whole feed */
let muted = true;
const muteSubs = new Set<() => void>();
const setMuted = (v: boolean) => {
  muted = v;
  muteSubs.forEach((f) => f());
};
const useMuted = () => useSyncExternalStore((f) => (muteSubs.add(f), () => void muteSubs.delete(f)), () => muted, () => true);

/** Like / save state per look, shared by the look on screen and the desktop side panel (both show the same counts). */
type Reaction = { liked: boolean; saved: boolean; likes: number };
const reactions = new Map<string, Reaction>();
const reactionSubs = new Set<() => void>();
const reactionOf = (l: Json): Reaction => reactions.get(str(l, 'id')) ?? { liked: flag(l, 'liked'), saved: flag(l, 'saved'), likes: int(l, 'likes') };
function useReactions(look: Json) {
  const nav = useAppNav();
  const id = str(look, 'id');
  const r = useSyncExternalStore(
    (f) => (reactionSubs.add(f), () => void reactionSubs.delete(f)),
    () => reactions.get(id),
    () => undefined,
  ) ?? reactionOf(look);
  const react = (kind: 'like' | 'save', force?: boolean) =>
    nav.requireSignIn(async () => {
      const cur = reactionOf(look);
      const on = force ?? !(kind === 'like' ? cur.liked : cur.saved);
      const next = kind === 'like' ? { ...cur, liked: on, likes: cur.likes + (on !== cur.liked ? (on ? 1 : -1) : 0) } : { ...cur, saved: on };
      reactions.set(id, next);
      reactionSubs.forEach((f) => f());
      try {
        await api.post(`/looks/${id}/react/${kind}`, { on });
      } catch {
        /* optimistic; the next feed load reconciles */
      }
    });
  return { ...r, react };
}

/** Share a look (native share sheet, else copy the link). */
async function shareLook(look: Json, brandName: string, copied: string) {
  const url = `${window.location.origin}/discover?look=${str(look, 'id')}`;
  try {
    if (navigator.share) await navigator.share({ url, title: str(look, 'caption') || brandName });
    else {
      await navigator.clipboard.writeText(url);
      toast(copied, { icon: Ic.share2 });
    }
  } catch {
    /* dismissed */
  }
}

/** Vertical clips keep the feed's 9:16; square and landscape clips use their real shape on desktop. */
function aspectOf(look: Json): number {
  const m = obj(look, 'media') ?? {};
  const w = num(m, 'width', 0);
  const h = num(m, 'height', 0);
  if (!w || !h || w / h < 0.95) return 9 / 16;
  return w / h;
}

const DESKTOP = '(min-width: 1024px)';
const useDesktop = () =>
  useSyncExternalStore(
    (f) => {
      const mq = window.matchMedia(DESKTOP);
      mq.addEventListener('change', f);
      return () => mq.removeEventListener('change', f);
    },
    () => window.matchMedia(DESKTOP).matches,
    () => false,
  );

const usable = (items: Json[]) => items.filter((l) => obj(l, 'media') && str(obj(l, 'media'), 'type'));

/** Full-screen, vertically swiped Looks. Double-tap to like; tags open the products; only the visible look plays. */
export function DiscoverScreen() {
  const t = useT();
  const feed = useInfiniteQuery({
    queryKey: ['looks'],
    initialPageParam: null as string | null,
    queryFn: ({ pageParam }) => api.get<Json>('/looks', { cursor: pageParam }),
    getNextPageParam: (l) => strN(l, 'nextCursor'),
  });
  const items = useMemo(() => usable((feed.data?.pages ?? []).flatMap((p) => list(p, 'items'))), [feed.data]);
  const scroller = useRef<HTMLDivElement>(null);
  const [index, setIndex] = useState(0);
  const want = useSearchParams().get('look');
  const jumped = useRef(false);
  const [visible, setVisible] = useState(true);

  useEffect(() => {
    const f = () => setVisible(!document.hidden);
    document.addEventListener('visibilitychange', f);
    return () => document.removeEventListener('visibilitychange', f);
  }, []);

  useEffect(() => {
    const el = scroller.current;
    if (!el) return;
    const onScroll = () => {
      const i = Math.round(el.scrollTop / Math.max(1, el.clientHeight));
      setIndex(i);
    };
    el.addEventListener('scroll', onScroll, { passive: true });
    return () => el.removeEventListener('scroll', onScroll);
  }, [items.length]);

  useEffect(() => {
    if (index >= items.length - 3 && feed.hasNextPage && !feed.isFetchingNextPage) void feed.fetchNextPage();
  }, [index, items.length, feed]);

  useEffect(() => {
    if (!want || jumped.current || !items.length) return;
    jumped.current = true;
    const i = items.findIndex((l) => str(l, 'id') === want);
    if (i > 0) requestAnimationFrame(() => scroller.current?.scrollTo({ top: i * scroller.current.clientHeight }));
  }, [want, items]);

  const step = (dir: 1 | -1) => {
    const el = scroller.current;
    if (el) el.scrollBy({ top: dir * el.clientHeight, behavior: 'smooth' });
  };

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      const el = scroller.current;
      if (!el || e.metaKey || e.ctrlKey || e.altKey || (e.target as HTMLElement)?.closest('input,textarea,[contenteditable]')) return;
      if (e.key === 'ArrowDown' || e.key === 'j') {
        e.preventDefault();
        el.scrollBy({ top: el.clientHeight, behavior: 'smooth' });
      } else if (e.key === 'ArrowUp' || e.key === 'k') {
        e.preventDefault();
        el.scrollBy({ top: -el.clientHeight, behavior: 'smooth' });
      } else if (e.key === 'm' || e.key === 'M') setMuted(!muted);
      else if (e.key === 'f' || e.key === 'F') void toggleFullscreen(el.querySelector<HTMLElement>('[data-look-active] [data-look-frame]'));
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, []);

  // Desktop: the wheel moves exactly one look per gesture (trackpads send dozens of events: one step, then a pause).
  useEffect(() => {
    const el = scroller.current;
    if (!el) return;
    let lockedUntil = 0;
    const onWheel = (e: WheelEvent) => {
      if (!window.matchMedia(DESKTOP).matches || e.ctrlKey || Math.abs(e.deltaY) < Math.abs(e.deltaX)) return;
      e.preventDefault();
      const now = performance.now();
      if (now < lockedUntil || Math.abs(e.deltaY) < 4) {
        if (now < lockedUntil) lockedUntil = Math.max(lockedUntil, now + 180);
        return;
      }
      lockedUntil = now + 650;
      el.scrollBy({ top: Math.sign(e.deltaY) * el.clientHeight, behavior: 'smooth' });
    };
    el.addEventListener('wheel', onWheel, { passive: false });
    return () => el.removeEventListener('wheel', onWheel);
  }, [items.length]);

  return (
    <main className="sw-theatre fixed inset-0 bg-canvas md:static md:h-[calc(100dvh-65px)] lg:fixed lg:inset-0 lg:z-30 lg:h-auto">
      {feed.isPending ? (
        <DiscoverSkeleton />
      ) : feed.isError && !items.length ? (
        <div className="flex h-full items-center justify-center">
          <LoadError error={feed.error} onRetry={() => void feed.refetch()} />
        </div>
      ) : !items.length ? (
        <div className="flex h-full items-center justify-center">
          <EmptyState title={t('looks.empty')} icon={Ic.compass} />
        </div>
      ) : (
        <div ref={scroller} className="h-full snap-y snap-mandatory overflow-y-auto overscroll-contain scrollbar-none" aria-label={t('tab.discover')}>
          {items.map((l, i) => (
            <section key={str(l, 'id')} data-look-active={i === index || undefined} className="relative flex h-full snap-start snap-always items-center justify-center md:overflow-hidden md:py-2 lg:py-3 xl:pr-[calc(var(--sw-panel)+48px)]">
              {/* Desktop: the look fills the height (9:16) and its own photo, blurred, fills the sides — a theatre, not
                  a small card on an empty page. */}
              {Math.abs(i - index) <= 1 && (
                <div aria-hidden className="pointer-events-none absolute inset-0 hidden md:block">
                  <div className="absolute inset-[-8%] scale-110 opacity-75 blur-3xl saturate-150 dark:opacity-50">
                    <SwImage media={obj(l, 'media')} aspect={null} rounded="" sizes="200px" />
                  </div>
                  <div className="absolute inset-0" style={{ background: 'radial-gradient(ellipse at center, transparent 30%, color-mix(in srgb, var(--sw-canvas) 55%, transparent) 100%)' }} />
                </div>
              )}
              {/* Desktop: the up / down buttons sit beside the look. */}
              <div className="contents lg:relative lg:block">
                {Math.abs(i - index) <= 2 ? <LookPage look={l} active={visible && i === index} near={Math.abs(i - index) === 1} /> : <div className="sw-look-size h-full w-full md:aspect-[9/16] md:w-auto lg:aspect-[var(--ar)] lg:h-auto lg:w-[var(--look-w)]" style={{ '--ar': aspectOf(l) } as React.CSSProperties} />}
                {i === index && (
                  <div className="absolute left-full top-1/2 ml-5 hidden -translate-y-1/2 flex-col gap-3 lg:flex">
                    <RoundButton icon={Ic.chevronUp} label={t('discover.prevLook')} disabled={i === 0} onPress={() => step(-1)} />
                    <RoundButton icon={Ic.chevronDown} label={t('discover.nextLook')} onPress={() => step(1)} />
                  </div>
                )}
              </div>
            </section>
          ))}
          <section className="flex h-full snap-start items-center justify-center xl:pr-[calc(var(--sw-panel)+48px)]">
            {feed.hasNextPage || feed.isFetchingNextPage ? (
              <ALoader size="lg" />
            ) : (
              <EmptyState title={t('looks.end.title')} body={t('looks.end.body')} icon={Ic.sparkles} action={<SwButton label={t('looks.end.top')} icon={Ic.chevronUp} variant="secondary" onPress={() => scroller.current?.scrollTo({ top: 0, behavior: 'smooth' })} />} />
            )}
          </section>
        </div>
      )}
      {items[index] && <SidePanel look={items[index]} />}
    </main>
  );
}

async function toggleFullscreen(frame: HTMLElement | null) {
  try {
    if (document.fullscreenElement) await document.exitFullscreen();
    else await frame?.requestFullscreen();
  } catch {
    /* refused (iframe, permissions) */
  }
}

const useFullscreen = () =>
  useSyncExternalStore(
    (f) => (document.addEventListener('fullscreenchange', f), () => document.removeEventListener('fullscreenchange', f)),
    () => !!document.fullscreenElement,
    () => false,
  );

/** The rails' round frosted arrow, used for up / down beside the look. */
function RoundButton({ icon, label, onPress, disabled }: { icon: Parameters<typeof Icon>[0]['icon']; label: string; onPress: () => void; disabled?: boolean }) {
  return (
    <button
      type="button"
      aria-label={label}
      disabled={disabled}
      onClick={onPress}
      className="flex size-11 items-center justify-center rounded-full border border-hairline bg-[color-mix(in_srgb,var(--sw-surface)_78%,transparent)] text-ink shadow-[0_8px_24px_rgba(0,0,0,.12)] backdrop-blur-md transition-opacity duration-200 hover:bg-surface disabled:opacity-35"
    >
      <Icon icon={icon} size={20} />
    </button>
  );
}

/**
 * Desktop (≥ 1280 px): the active look's details beside the video on a glass panel — source and account, the full
 * caption, the products always visible (2-column cards, no sheet), and like / save / share as a row. Its content
 * cross-fades (150 ms) when the look changes and the products stagger in.
 */
function SidePanel({ look }: { look: Json }) {
  const t = useT();
  const brand = useBrand();
  const { liked, saved, likes, react } = useReactions(look);
  const products = list(look, 'tags')
    .map((x) => obj(x, 'product'))
    .filter((p): p is Json => !!p);
  return (
    <aside
      aria-label={t('discover.shopThisLook')}
      className="fixed bottom-3 right-6 top-[77px] z-20 hidden w-[var(--sw-panel)] flex-col overflow-hidden rounded-md border border-hairline shadow-[0_30px_80px_rgba(0,0,0,.18)] backdrop-blur-2xl xl:flex"
      style={{ background: 'color-mix(in srgb, var(--sw-surface) 72%, transparent)' }}
      data-discover-panel
    >
      <div key={str(look, 'id')} className="flex min-h-0 flex-1 flex-col" style={{ animation: 'sw-fade-in 150ms var(--sw-ease-atelier) both' }}>
        <div className="min-h-0 flex-1 overflow-y-auto p-5 scrollbar-none">
          {sourceOf(look) !== 'editorial' && <SourceChip look={look} />}
          {strN(look, 'caption') && <p className="t-display-s whitespace-pre-line text-ink">{str(look, 'caption')}</p>}
          {strN(look, 'credit') && <p className="t-caption mt-1 text-muted">{str(look, 'credit')}</p>}
          {products.length > 0 && (
            <>
              <p className="t-label mb-3 mt-6 text-muted">
                {t('discover.shopThisLook')} · {products.length}
              </p>
              <div className="grid grid-cols-2 gap-x-3 gap-y-5">
                {products.map((p, k) => (
                  <div key={str(p, 'id') || k} className="sw-reveal" style={{ '--i': k, '--rise': '10px' } as React.CSSProperties}>
                    <ProductCard product={p} sizes="180px" />
                  </div>
                ))}
              </div>
            </>
          )}
        </div>
        <div className="flex items-center gap-1 border-t border-hairline px-3 py-2">
          <PanelAction icon={<HeartIcon filled={liked} size={22} />} label={String(likes)} aria={liked ? t('looks.liked') : t('looks.like')} onPress={() => void react('like')} />
          <PanelAction icon={<Icon icon={saved ? Ic.bookmarkCheck : Ic.bookmark} size={22} />} label={saved ? t('looks.saved') : t('looks.save')} onPress={() => void react('save')} />
          <PanelAction icon={<Icon icon={Ic.share2} size={22} />} label={t('common.share')} onPress={() => void shareLook(look, brand.name, t('looks.linkCopied'))} />
        </div>
      </div>
    </aside>
  );
}

function PanelAction({ icon, label, aria, onPress }: { icon: React.ReactNode; label: string; aria?: string; onPress: () => unknown }) {
  const [pending, run] = usePending();
  return (
    <button type="button" onClick={() => void run(onPress)} disabled={pending} aria-busy={pending || undefined} aria-label={aria ?? label} className="t-title-s flex h-11 flex-1 items-center justify-center gap-2 rounded-full text-ink hover:bg-[color-mix(in_srgb,var(--sw-ink)_6%,transparent)]">
      <PendingSwap pending={pending} size="sm">
        {icon}
      </PendingSwap>
      <span className="truncate">{label}</span>
    </button>
  );
}

function DiscoverSkeleton() {
  return (
    <div className="relative h-full md:mx-auto md:my-2 md:aspect-[9/16] md:h-[calc(100%-16px)] md:overflow-hidden md:rounded-md lg:my-3 lg:h-[calc(100dvh-24px)] xl:-translate-x-[calc((var(--sw-panel)+48px)/2)]">
      <SkeletonLoader />
      <Skeleton h="100%" r={0} className="absolute inset-0" />
      <div className="absolute bottom-[calc(108px+env(safe-area-inset-bottom))] right-3 flex flex-col gap-5 md:bottom-6">
        <SkeletonAvatar size={44} />
        <SkeletonAvatar size={44} />
        <SkeletonAvatar size={44} />
      </div>
      <div className="absolute bottom-[calc(108px+env(safe-area-inset-bottom))] left-5 right-[88px] flex flex-col gap-2 md:bottom-6">
        <SkeletonLine w={220} h={22} />
        <SkeletonLine w={150} h={22} />
        <Skeleton w={200} h={48} r={999} className="mt-2" />
      </div>
    </div>
  );
}

function LookPage({ look, active, near }: { look: Json; active: boolean; near: boolean }) {
  const t = useT();
  const brand = useBrand();
  const nav = useAppNav();
  const isMuted = useMuted();
  const desktop = useDesktop();
  const fullscreen = useFullscreen();
  const media = obj(look, 'media') ?? {};
  const isVideo = str(media, 'type') === 'VIDEO';
  const hlsUrl = strN(media, 'hlsUrl');
  const mp4Url = strN(media, 'url');
  const videoUrl = hlsUrl || mp4Url;
  const { liked, saved, likes, react } = useReactions(look);
  const [burst, setBurst] = useState(0);
  const frame = useRef<HTMLDivElement>(null);
  const [buffering, setBuffering] = useState(isVideo);
  const [failed, setFailed] = useState(false);
  const video = useRef<HTMLVideoElement>(null);
  const lastTap = useRef(0);
  const id = str(look, 'id');
  const tags = list(look, 'tags').filter((x) => obj(x, 'product'));
  const products = tags.map((x) => obj(x, 'product')!);

  const share = () => shareLook(look, brand.name, t('looks.linkCopied'));

  const onTap = () => {
    const now = Date.now();
    if (now - lastTap.current < 300) {
      setBurst((n) => n + 1);
      void react('like', true);
    }
    lastTap.current = now;
  };

  return (
    <div
      ref={frame}
      data-look-frame
      className="sw-look-size relative h-full w-full overflow-hidden md:aspect-[9/16] md:w-auto md:rounded-md md:shadow-[0_30px_80px_rgba(0,0,0,.28)] lg:aspect-[var(--ar)] lg:h-auto lg:w-[var(--look-w)] lg:bg-black"
      style={{ '--ar': aspectOf(look) } as React.CSSProperties}
      onClick={onTap}
      onDoubleClick={desktop ? () => void toggleFullscreen(frame.current) : undefined}
    >
      <SwImage media={media} aspect={null} rounded="" sizes="(min-width:1024px) 1200px, (min-width:768px) 600px, 100vw" priority={active} />
      {isVideo && videoUrl && !failed && (
        <StreamVideo
          ref={video}
          hls={hlsUrl}
          mp4={mp4Url}
          poster={strN(media, 'posterUrl')}
          active={active}
          near={near}
          muted={isMuted}
          className="absolute inset-0 h-full w-full object-cover"
          onBuffering={setBuffering}
          onError={() => setFailed(true)}
        />
      )}
      {/* Everything drawn over the look's media stays light-on-dark (own gradient scrim) so it reads on any photo,
          whatever the shopper's theme; the page around it follows the theme. */}
      <div data-theme="dark" className="contents">
      <div className="pointer-events-none absolute inset-0" style={{ background: 'linear-gradient(to bottom, rgba(14,14,16,.35), rgba(14,14,16,0) 25%, rgba(14,14,16,0) 60%, rgba(14,14,16,.75))' }} />
      {/* product pins at their x/y, clamped clear of the bars and the action column */}
      {tags.map((tg, i) => {
        const p = obj(tg, 'product')!;
        const x = Math.min(Math.max(num(tg, 'x', 0.5), 0.04), 0.72);
        const y = Math.min(Math.max(num(tg, 'y', 0.5), 0.14), 0.62);
        return (
          <button
            key={i}
            type="button"
            aria-label={str(p, 'title')}
            onClick={(e) => {
              e.stopPropagation();
              void nav.openProduct(p);
            }}
            className="absolute flex size-11 -translate-x-1/2 -translate-y-1/2 items-center justify-center"
            style={{ left: `${x * 100}%`, top: `${y * 100}%` }}
          >
            <span className="block size-7 rounded-full" style={{ background: 'rgba(245,242,236,.9)', boxShadow: '0 0 0 6px rgba(14,14,16,.2)' }} />
          </button>
        );
      })}
      {burst > 0 && (
        <span key={burst} className="pointer-events-none absolute inset-0 flex items-center justify-center" style={{ animation: 'sw-heart-burst 700ms var(--sw-ease-atelier) both' }}>
          <HeartIcon filled size={96} color="#F5F2EC" />
        </span>
      )}
      {buffering && active && isVideo && !failed && (
        <span className="absolute inset-x-0 top-[calc(env(safe-area-inset-top)+16px)] flex justify-center">
          <ALoader size="xs" color="#F5F2EC" />
        </span>
      )}
      {isVideo && !failed && (
        <button type="button" onClick={(e) => { e.stopPropagation(); setMuted(!isMuted); }} aria-label={isMuted ? t('looks.unmute') : t('looks.mute')} aria-keyshortcuts="M" className="absolute right-3 top-[calc(env(safe-area-inset-top)+8px)] flex size-12 items-center justify-center rounded-full text-ink lg:right-[68px]" style={{ background: 'rgba(0,0,0,.22)' }}>
          <Icon icon={isMuted ? Ic.volumeX : Ic.volume2} size={22} />
        </button>
      )}
      <button
        type="button"
        onClick={(e) => {
          e.stopPropagation();
          void toggleFullscreen(frame.current);
        }}
        aria-label={fullscreen ? t('discover.exitFullscreen') : t('discover.fullscreen')}
        aria-keyshortcuts="F"
        className="absolute right-3 top-2 hidden size-12 items-center justify-center rounded-full text-ink lg:flex"
        style={{ background: 'rgba(0,0,0,.22)' }}
        data-fullscreen-button
      >
        <Icon icon={fullscreen ? Ic.minimize : Ic.maximize} size={20} />
      </button>
      <div className="absolute bottom-[calc(100px+env(safe-area-inset-bottom))] right-2 flex flex-col rounded-full py-1 md:bottom-6 xl:hidden" style={{ background: 'rgba(0,0,0,.22)' }} onClick={(e) => e.stopPropagation()}>
        <Action icon={<HeartIcon filled={liked} size={26} color="#F5F2EC" />} label={String(likes)} aria={liked ? t('looks.liked') : t('looks.like')} onPress={() => void react('like')} />
        <Action icon={<Icon icon={saved ? Ic.bookmarkCheck : Ic.bookmark} size={26} />} label={saved ? t('looks.saved') : t('looks.save')} onPress={() => void react('save')} />
        <Action icon={<Icon icon={Ic.share2} size={26} />} label={t('common.share')} onPress={() => void share()} />
      </div>
      <div className="absolute bottom-[calc(100px+env(safe-area-inset-bottom))] left-5 right-[88px] md:bottom-6 xl:hidden" onClick={(e) => e.stopPropagation()}>
        {sourceOf(look) !== 'editorial' && <SourceChip look={look} />}
        {strN(look, 'caption') && <p className="t-display-s line-clamp-3 text-ink">{str(look, 'caption')}</p>}
        {strN(look, 'credit') && <p className="t-caption mt-1 text-muted">{str(look, 'credit')}</p>}
        {products.length > 0 && (
          <div className="mt-4">
            <SwButton
              label={`${t('looks.shopThisLook')} · ${products.length}`}
              icon={Ic.shoppingBag}
              variant="premium"
              onPress={() =>
                openSheet(() => (
                  <div className="pb-6">
                    <ProductRail items={products} className="md:!px-5" />
                  </div>
                ), { title: t('looks.shopThisLook'), wide: true })
              }
            />
          </div>
        )}
      </div>
      </div>
    </div>
  );
}

/** Frosted "badge · @handle · 2h" above a social clip's caption; links to the permalink when the server sends one. */
function SourceChip({ look }: { look: Json }) {
  const t = useT();
  const source = sourceOf(look);
  const handle = strN(obj(look, 'account') ?? {}, 'handle');
  const who = source === 'whatsapp' ? t('social.whatsapp') : source === 'facebook' ? (strN(obj(look, 'account') ?? {}, 'name') ?? t('social.facebook')) : handle ? `@${handle}` : t('social.instagram');
  const ago = socialAgo(t, strN(look, 'postedAt'));
  const chip = (
    <FrostedPill className="mb-3 py-1 pl-1 pr-3">
      <SourceBadge source={source} size={18} border={false} />
      {ago ? `${who} · ${ago}` : who}
    </FrostedPill>
  );
  const link = strN(look, 'permalink');
  return link ? <a href={link} target="_blank" rel="noreferrer" aria-label={t(viewOnKey(source))} className="inline-block">{chip}</a> : chip;
}

function Action({ icon, label, aria, onPress }: { icon: React.ReactNode; label: string; aria?: string; onPress: () => unknown }) {
  const [pending, run] = usePending();
  return (
    <button type="button" onClick={() => void run(onPress)} disabled={pending} aria-busy={pending || undefined} aria-label={aria ?? label} className="flex h-[68px] w-14 flex-col items-center justify-center text-ink">
      <span className="flex h-10 w-12 items-center justify-center">
        <PendingSwap pending={pending} size="md">
          {icon}
        </PendingSwap>
      </span>
      <span className="t-caption max-w-[52px] truncate text-ink">{label}</span>
    </button>
  );
}
