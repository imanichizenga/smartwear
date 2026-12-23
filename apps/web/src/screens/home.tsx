'use client';

import { SiteFooter } from '@/components/shell/site-footer';
import { LinkPendingIcon, NavLink } from '@/components/ui/nav-link';
import { useEffect, useRef, useState } from 'react';
import { CategoryTile, ProductGrid, ProductRail } from '@/components/product/product-card';
import { AppBar } from '@/components/shell/app-shell';
import { PendingSwap, SwButton } from '@/components/ui/button';
import { cn } from '@/components/ui/cn';
import { categoryIcon, Ic, Icon } from '@/components/ui/icons';
import { Bump, ChoiceChip, LoadError, Reveal, RollingText, SectionHeader, Skeleton, SkeletonLoader } from '@/components/ui/kit';
import { PLink } from '@/components/ui/plink';
import { RailHint } from '@/components/ui/rail-hint';
import { StreamVideo, smallVideo } from '@/components/ui/stream-video';
import { openStories, useStoriesOpen } from '@/components/home/stories';
import { PostsSection } from '@/components/social/posts';
import { SourceBadge, SourceRing, sourceOf, storyLabel } from '@/components/social/social';
import { SwImage } from '@/components/ui/sw-image';
import { api } from '@/lib/api';
import { useHome, useNow, usePending, useReducedMotion, useT, useWishlist } from '@/lib/hooks';
import { flag, int, list, obj, str, strN, type Json } from '@/lib/json';
import { linkHref, useAppNav } from '@/lib/nav';
import { useTransitionRouter } from '@/lib/use-pending';
import { BrandLogo } from '@/components/brand/logo';
import { BrandWordmark } from '@/components/brand/wordmark';
import { CategoriesMenuButton } from '@/components/home/categories-menu';
import { Hero } from '@/components/home/hero';
import { CategoryBarRow } from '@/components/home/category-bar';

/** Home is whatever the admin's Home Layout builder says, in order. */
export function HomeScreen({ initial }: { initial?: Json | null }) {
  const home = useHome(initial);
  // Reuse the matching story photograph without fetching an extra product gallery.
  const sections = list(home.data, 'sections');
  const covers = new Map<string, Json>();
  for (const story of list(sections.find((s) => s.type === 'stories'), 'items')) {
    const cover = obj(story, 'cover');
    const video = list(story, 'items').find((item) => item.media?.type === 'VIDEO');
    if (cover?.type === 'IMAGE' && video?.media.id) covers.set(video.media.id, cover);
  }
  const t = useT();
  return (
    <main className="pb-tabbar min-h-dvh">
      <h1 className="sr-only">{t('brand.name')} — {t('brand.tagline')}</h1>
      <HomeHeader />
      <div className="sw-container">
        {home.isPending ? (
          <HomeSkeleton />
        ) : home.isError && !home.data ? (
          <div className="flex min-h-[60vh] items-center justify-center">
            <LoadError error={home.error} onRetry={() => void home.refetch()} />
          </div>
        ) : (
          sections.map((s, i) => (
            <Reveal key={str(s, 'id') || i} index={Math.min(i, 4)} offset={18}>
              <HomeSection s={s.type === 'hero' ? {
                ...s, items: list(s, 'items').map((b) => ({ ...b, photo: covers.get(b.media?.id) })),
              } : s} t={t} />
            </Reveal>
          ))
        )}
      </div>
      {home.data && <SiteFooter className="mt-12" />}
    </main>
  );
}

function HomeHeader() {
  const t = useT();
  const nav = useAppNav();
  const count = useWishlist().data?.size ?? 0;
  const [wishPending, runWish] = usePending();
  // `contents`: the wrapper adds no box, so the sticky AppBar pins to the page (as the app's pinned header does)
  // instead of scrolling away with a 60 px wrapper. Logo + wordmark on the left; wishlist and the categories menu
  // (hanger) right. Notifications live in Profile (the tab carries a dot while anything is unread).
  return (
    <div className="contents md:hidden">
      <AppBar
        title={
          <span className="flex min-w-0 items-center gap-[10px]">
            <BrandLogo />
            {/* Sized to the space left beside the actions (container units), so the whole name always shows. */}
            <span className="block min-w-0 flex-1 [container-type:inline-size]">
              <BrandWordmark className="t-wordmark sw-wordmark-fit block whitespace-nowrap" />
            </span>
          </span>
        }
        titleClass=""
        onBack={undefined}
        className="!h-[60px] !px-1"
        actions={
          <>
            <button
              type="button"
              aria-label={count > 0 ? `${t('profile.wishlist')}, ${count}` : t('profile.wishlist')}
              aria-busy={wishPending || undefined}
              disabled={wishPending}
              onClick={() => void runWish(() => nav.requireSignIn(() => nav.router.push('/wishlist')))}
              className="sw-press-dip flex min-h-11 min-w-11 flex-col items-center justify-center px-1 text-ink"
              data-wishlist-button
            >
              <span className="sw-header-icon relative flex size-7 items-center justify-center">
                <PendingSwap pending={wishPending}>
                  <Icon icon={Ic.heart} size={22} />
                </PendingSwap>
                <span className="absolute -right-2 -top-1 flex h-4 min-w-4 items-center justify-center rounded-lg bg-accent px-1 text-[10px] font-bold leading-none text-on-accent transition-transform duration-[240ms]" style={{ transform: count > 0 ? 'scale(1)' : 'scale(0)' }}>
                  {count > 99 ? '99+' : count}
                </span>
              </span>
              <span className="sw-header-label mt-0.5 whitespace-nowrap" aria-hidden data-wishlist-label>
                {t('header.wishlist')}
              </span>
            </button>
            <CategoriesMenuButton />
          </>
        }
      />
    </div>
  );
}

function HomeSection({ s, t }: { s: Json; t: (k: string, v?: Record<string, string | number>) => string }) {
  const title = strN(s, 'title');
  const items = list(s, 'items');
  switch (str(s, 'type')) {
    case 'category_bar':
      // Menu (default): the categories live in the header's hanger menu; chips / circles bring the row back.
      return str(s, 'style', 'menu') === 'menu' ? null : <CategoryBarRow section={s} />;
    case 'stories':
      return <Stories items={items} />;
    case 'hero':
      return <Hero items={items} autoAdvance={int(s, 'autoAdvanceMs', 5500)} />;
    case 'banner':
      return items.length ? <Hero items={items.slice(0, 1)} autoAdvance={0} /> : null;
    case 'new_in':
    case 'product_rail':
    case 'recently_viewed': {
      if (!items.length) return null;
      const href = linkHref(obj(s, 'link'), title ?? undefined) ?? `/c/all?title=${encodeURIComponent(title ?? '')}`;
      return (
        <section>
          <SectionHeader title={title ?? t('home.newIn')} subtitle={strN(s, 'subtitle')} viewAllHref={href} />
          <RailWithArrows items={items} />
        </section>
      );
    }
    case 'collections':
      return items.length ? <Collections title={title ?? t('home.collections')} items={items} /> : null;
    case 'drop_countdown':
      return obj(s, 'drop') ? <DropCountdown drop={obj(s, 'drop')!} /> : null;
    case 'category_tiles':
      return items.length ? <CategoryTiles title={title ?? t('home.collections')} items={items} /> : null;
    case 'for_you':
      return items.length ? (
        <section>
          <SectionHeader title={title ?? t('home.forYou')} subtitle={strN(s, 'subtitle')} />
          <div className="px-5 md:px-0">
            <ProductGrid items={items.slice(0, 10)} className="[&>*:nth-child(n+9)]:hidden lg:[&>*:nth-child(n+9)]:block lg:[&>*:nth-child(n+9)]:max-xl:hidden" />
          </div>
        </section>
      ) : null;
    case 'brand_spotlight':
      return obj(s, 'brand') ? <BrandSpotlight brand={obj(s, 'brand')!} items={items} title={title} /> : null;
    case 'beauty_corner':
      return items.length ? <BeautyCorner title={title ?? t('home.beautyCorner')} categories={list(s, 'categories')} items={items} /> : null;
    case 'posts':
      return items.length ? <PostsSection s={s} /> : null;
    case 'looks_teaser':
      return items.length ? <LooksTeaser title={title ?? t('looks.shopThisLook')} items={items} /> : null;
    default:
      return null;
  }
}

/* ------------------------------------------------------------------ rails with desktop arrows */

/** A product rail; the chevrons and the fading edge live in ProductRail (RailHint), on phones as well. */
export function RailWithArrows({ items, cardWidth = 156 }: { items: Json[]; cardWidth?: number }) {
  return <ProductRail items={items} cardWidth={cardWidth} />;
}

/* ------------------------------------------------------------------ stories */

function Stories({ items }: { items: Json[] }) {
  const t = useT();
  if (!items.length) return null;
  return (
    <RailHint className="[--story-center:46px] md:[--story-center:66px]" arrowTop="var(--story-center)">
    <div className="sw-rail gap-4 px-5 pt-3 md:px-0 md:pt-6">
      {items.map((st, i) => {
        const source = sourceOf(st);
        const label = storyLabel(t, st);
        const seen = flag(st, 'seen');
        return (
          <button key={str(st, 'id')} type="button" onClick={() => openStories(items, i)} className="press flex w-[68px] flex-col items-center md:w-[84px]" aria-label={source === 'editorial' ? label : t('social.storyFrom', { name: label })}>
            {source === 'editorial' ? (
              <span className="block size-[68px] rounded-full p-[2.5px] md:size-[84px]" style={{ border: `1.5px solid ${seen ? 'var(--sw-hairline)' : 'var(--sw-accent)'}` }}>
                <span className="block h-full w-full overflow-hidden rounded-full">
                  <SwImage media={obj(st, 'cover')} aspect={1} rounded="rounded-full" sizes="168px" />
                </span>
              </span>
            ) : (
              <span className="relative block size-[68px] md:size-[84px]">
                {/* A new item arriving pops the bubble (the app's Bump). */}
                <Bump value={list(st, 'items').length} className="h-full w-full">
                  <SourceRing source={source} seen={seen} className="h-full w-full">
                    <span className="block h-full w-full overflow-hidden rounded-full">
                      <SwImage media={obj(st, 'cover')} aspect={1} rounded="rounded-full" sizes="168px" />
                    </span>
                  </SourceRing>
                </Bump>
                <SourceBadge source={source} className="absolute -bottom-px -right-px" />
              </span>
            )}
            <span className="t-caption mt-2 w-full truncate text-center text-ink">{label}</span>
          </button>
        );
      })}
    </div>
    </RailHint>
  );
}

/* ------------------------------------------------------------------ collections */

function Collections({ title, items }: { title: string; items: Json[] }) {
  return (
    <section>
      <SectionHeader title={title} />
      <RailHint arrowTop="calc((100% - 96px) / 2)">
      <div className="sw-rail gap-4 px-5 md:gap-6 md:px-0">
        {items.map((c) => (
          <PLink key={str(c, 'id')} href={`/collection/${encodeURIComponent(str(c, 'slug') || str(c, 'id'))}?title=${encodeURIComponent(str(c, 'title'))}`} label={str(c, 'title')} className="w-60 md:w-[300px] lg:w-[340px]">
            <SwImage media={obj(c, 'cover')} sizes="340px" alt={str(c, 'title')} />
            <p className="t-display-s mt-3 text-ink">{str(c, 'title')}</p>
            <p className="t-body-s mt-1 line-clamp-2 text-muted">{str(c, 'subtitle')}</p>
          </PLink>
        ))}
      </div>
      </RailHint>
    </section>
  );
}

/* ------------------------------------------------------------------ drop countdown (real data only) */

function DropCountdown({ drop }: { drop: Json }) {
  const t = useT();
  const nav = useAppNav();
  const now = useNow(1000);
  const [subscribed, setSubscribed] = useState(flag(drop, 'subscribed'));
  const at = Date.parse(str(drop, 'launchesAt'));
  if (!at || at - now <= 0) return null;
  const left = Math.floor((at - now) / 1000);
  const parts: [number, string][] = [
    [Math.floor(left / 86400), 'D'],
    [Math.floor(left / 3600) % 24, 'H'],
    [Math.floor(left / 60) % 60, 'M'],
    [left % 60, 'S'],
  ];
  const id = str(drop, 'id');
  return (
    <div className="px-5 pt-10 md:px-0">
      <div data-theme="dark" className="sw-sheen flex h-[232px] overflow-hidden rounded-md bg-canvas md:h-[280px]" style={{ ['--sheen-delay' as string]: '900ms' }}>
        <div className="w-32 shrink-0 md:w-[38%]">
          <SwImage media={obj(drop, 'cover')} aspect={null} rounded="" sizes="(min-width:768px) 40vw, 128px" />
        </div>
        <div className="flex min-w-0 flex-1 flex-col justify-center p-5 md:p-10">
          <p className="t-label-s text-accent">{t('home.dropIn')}</p>
          <p className="t-display-s mt-2 text-ink md:t-display-m">{str(drop, 'title')}</p>
          <div className="mt-4 flex items-baseline">
            {parts.map(([v, u]) => (
              <span key={u} className="flex items-baseline">
                <RollingText live text={String(v).padStart(2, '0')} className="t-price-m tabular text-ink md:t-price-l" />
                <span className="t-caption ml-0.5 mr-3 text-muted">{u}</span>
              </span>
            ))}
          </div>
          <div className="mt-4">
            <SwButton
              label={subscribed ? t('home.notifyOn') : t('home.notifyMe')}
              icon={subscribed ? Ic.bookmarkCheck : Ic.bell}
              variant="premium"
              onPress={
                subscribed
                  ? null
                  : () =>
                      nav.requireSignIn(
                        async () => {
                          await api.post(`/collections/${id}/notify`);
                          setSubscribed(true);
                        },
                        { kind: 'notify', collectionId: id },
                      )
              }
            />
          </div>
        </div>
      </div>
    </div>
  );
}

/* ------------------------------------------------------------------ categories */

function CategoryTiles({ title, items }: { title: string; items: Json[] }) {
  return (
    <section>
      <SectionHeader title={title} />
      <div className="sw-rail gap-3 px-5 md:hidden">
        {items.map((c) => (
          <CategoryTile key={str(c, 'id')} category={c} />
        ))}
      </div>
      <div className="hidden grid-cols-6 gap-5 md:grid lg:grid-cols-8 xl:grid-cols-9">
        {items.map((c) => (
          <CategoryTile key={str(c, 'id')} category={c} fluid />
        ))}
      </div>
    </section>
  );
}

/* ------------------------------------------------------------------ brand spotlight */

function BrandSpotlight({ brand, items, title }: { brand: Json; items: Json[]; title: string | null }) {
  return (
    <section>
      <SectionHeader title={title ?? str(brand, 'name')} />
      <div className="md:grid md:grid-cols-[1.25fr_1fr] md:items-center md:gap-10">
        <div className="px-5 md:px-0">
          <SwImage media={obj(brand, 'cover')} aspect={16 / 10} sizes="(min-width:768px) 55vw, 100vw" alt={str(brand, 'name')} />
        </div>
        <div className="px-5 pb-5 pt-4 md:p-0">
          <p className="t-display-s text-ink md:t-display-m">{str(brand, 'name')}</p>
          <p className="t-body-s mt-2 line-clamp-3 text-muted md:t-body-m md:line-clamp-5">{str(brand, 'story')}</p>
          {str(brand, 'slug') && (
            <NavLink href={`/brand/${encodeURIComponent(str(brand, 'slug'))}`} className="t-label link-accent mt-5 inline-block text-ink">
              {str(brand, 'name')} →
            </NavLink>
          )}
        </div>
      </div>
      {items.length > 0 && (
        <div className="md:mt-8">
          <RailWithArrows items={items} cardWidth={140} />
        </div>
      )}
    </section>
  );
}

/* ------------------------------------------------------------------ beauty corner */

function BeautyCorner({ title, categories, items }: { title: string; categories: Json[]; items: Json[] }) {
  const router = useTransitionRouter();
  return (
    <section className="relative mt-10 pb-8">
      <div aria-hidden className="absolute inset-y-0 left-1/2 w-screen -translate-x-1/2 bg-blush" />
      <div className="relative">
        <SectionHeader title={title} className="!pt-8" />
        {categories.length > 0 && (
          <div className="sw-rail gap-2 px-5 md:px-0">
            {categories.map((c) => (
              <ChoiceChip
                key={str(c, 'id')}
                label={str(c, 'name')}
                selected={false}
                leading={<Icon icon={categoryIcon(str(c, 'icon'))} size={16} />}
                onPress={() => router.push(`/c/${encodeURIComponent(str(c, 'slug'))}?title=${encodeURIComponent(str(c, 'name'))}`)}
              />
            ))}
          </div>
        )}
        <div className="mt-5">
          <RailWithArrows items={items} />
        </div>
      </div>
    </section>
  );
}

/* ------------------------------------------------------------------ looks teaser */

function LooksTeaser({ title, items }: { title: string; items: Json[] }) {
  const rail = useRef<HTMLDivElement>(null);
  const [current, setCurrent] = useState(-1);
  const storyOpen = useStoriesOpen();
  useEffect(() => {
    const el = rail.current;
    if (!el || !window.IntersectionObserver) return;
    const ratios = new Map<Element, number>();
    const observer = new IntersectionObserver((entries) => {
      for (const e of entries) ratios.set(e.target, e.intersectionRatio);
      // Play one prominent preview. Other cards keep their cached posters.
      const best = Array.from(el.children).findIndex((card, i) =>
        items[i]?.media?.type === 'VIDEO' && (ratios.get(card) ?? 0) >= 0.8);
      setCurrent(best);
    }, { threshold: [0, 0.8, 1] });
    for (const card of el.children) observer.observe(card);
    return () => observer.disconnect();
  }, [items]);
  return (
    <section>
      <SectionHeader title={title} viewAllHref="/discover" />
      <RailHint>
      <div ref={rail} className="sw-rail gap-3 px-5 md:gap-4 md:px-0">
        {items.map((l, i) => (
          <PLink key={str(l, 'id')} href={`/discover?look=${encodeURIComponent(str(l, 'id'))}`} label={str(l, 'caption')} className="w-[146px] md:w-[180px] lg:w-[200px]">
            <span className="relative block">
              <SwImage media={obj(l, 'media')} aspect={9 / 16} sizes="200px" />
              {current === i && !storyOpen && <StreamVideo active near={false} muted
                mp4={strN(l.media, 'previewUrl') || smallVideo(l.media) || strN(l.media, 'url')}
                poster={strN(l.media, 'posterUrl')} className="absolute inset-0 h-full w-full rounded-xs object-cover" />}
              <span className="absolute bottom-3 left-3 text-[#F5F2EC]">
                <Icon icon={Ic.play} size={16} fill="currentColor" />
              </span>
            </span>
          </PLink>
        ))}
      </div>
      </RailHint>
    </section>
  );
}

/* ------------------------------------------------------------------ skeleton */

function HomeSkeleton() {
  return (
    <div className="relative p-5 md:px-0 md:pt-6">
      <SkeletonLoader top={220} />
      <div className="flex gap-4 overflow-hidden">
        {Array.from({ length: 9 }, (_, i) => (
          <Skeleton key={i} w={60} h={60} r={30} className="shrink-0 md:!size-[84px]" />
        ))}
      </div>
      <div className="mt-6 w-full">
        <Skeleton className="max-h-[78svh] lg:hidden" aspect={4 / 5} />
        <Skeleton className="hidden max-h-[560px] lg:block" aspect={16 / 7} />
      </div>
      <Skeleton w={160} h={24} className="mt-8" />
      <div className="mt-4 grid grid-cols-2 gap-4 sm:grid-cols-3 lg:grid-cols-5">
        {Array.from({ length: 5 }, (_, i) => (
          <Skeleton key={i} aspect={4 / 5} className={cn(i >= 2 && 'hidden sm:block', i >= 3 && 'sm:hidden lg:block')} />
        ))}
      </div>
    </div>
  );
}
