'use client';

import { usePathname } from 'next/navigation';
import { useEffect, useState, type ReactNode } from 'react';
import { useCart, usePending, useT, useWishlist } from '@/lib/hooks';
import { int } from '@/lib/json';
import { useSession } from '@/lib/session';
import { useBrand } from '@/lib/brand';
import { BrandLogo } from '../brand/logo';
import { BrandWordmark } from '../brand/wordmark';
import { cn } from '../ui/cn';
import { Ic, Icon, type IconType } from '../ui/icons';
import { Bump } from '../ui/kit';
import { LinkPendingIcon, NavLink } from '../ui/nav-link';
import { PendingSwap } from '../ui/button';
import { restoreTabScroll } from './tab-fade';
import { CategoriesMenuButton } from '../home/categories-menu';
import { useUnread } from '@/lib/unread';

const TABS: { href: string; icon: IconType; key: string }[] = [
  { href: '/', icon: Ic.house, key: 'tab.home' },
  { href: '/discover', icon: Ic.compass, key: 'tab.discover' },
  { href: '/search', icon: Ic.search, key: 'tab.search' },
  { href: '/bag', icon: Ic.shoppingBag, key: 'tab.bag' },
  { href: '/profile', icon: Ic.user, key: 'tab.profile' },
];
const tabIndex = (p: string) => (p === '/' ? 0 : TABS.findIndex((t, i) => i > 0 && (p === t.href || p.startsWith(`${t.href}/`))));

/** 6 px accent dot (unread notifications on Profile), scaling in and out like the badges. */
function Dot({ on, className }: { on: boolean; className?: string }) {
  return <span aria-hidden data-unread-dot={on} className={cn('pointer-events-none absolute size-1.5 rounded-full bg-accent transition-transform duration-[240ms] ease-[cubic-bezier(0.34,1.56,0.64,1)]', className)} style={{ transform: on ? 'scale(1)' : 'scale(0)' }} />;
}

function Badge({ n, className }: { n: number; className?: string }) {
  return (
    <span className={cn('pointer-events-none absolute transition-transform duration-[240ms] ease-[cubic-bezier(0.34,1.56,0.64,1)]', className)} style={{ transform: n > 0 ? 'scale(1)' : 'scale(0)' }}>
      <Bump value={n}>
        <span className="flex h-4 min-w-4 items-center justify-center rounded-lg bg-accent px-1 text-[10px] font-bold leading-none text-on-accent">{n > 99 ? '99+' : n > 0 ? n : ''}</span>
      </Bump>
    </span>
  );
}

/** Five tabs in a floating, frosted bar with thin icons (phones). On Discover it turns smoky over the photography. */
export function TabBar() {
  const t = useT();
  const pathname = usePathname();
  const i = tabIndex(pathname);
  const bag = int(useCart().data, 'itemCount');
  const unread = useUnread();
  // The tapped tab lights up at once, even while its page is still on the way (as the app's bar does): the shopper
  // sees the tap landed. Tied to the page it was tapped on, so it gives way to the route as soon as that changes.
  const [tapped, setTapped] = useState<{ on: string; k: number } | null>(null);
  if (i < 0 || (TABS[i]!.href !== pathname && i !== 0)) return null;
  const shown = tapped && tapped.on === pathname ? tapped.k : i;
  const onDark = false; // the bar follows the theme on every tab, Discover included
  return (
    <nav aria-label="Main" className="fixed inset-x-5 bottom-[calc(12px+env(safe-area-inset-bottom))] z-40 md:hidden">
      <div
        className="relative mx-auto flex h-16 max-w-[520px] overflow-hidden rounded-full border backdrop-blur-xl"
        style={{
          background: onDark ? 'rgba(0,0,0,.35)' : 'color-mix(in srgb, var(--sw-surface) 82%, transparent)',
          borderColor: onDark ? 'rgba(255,255,255,.12)' : 'var(--sw-hairline)',
          WebkitBackdropFilter: 'blur(20px)',
        }}
      >
        {/* The pill glides to the selected tab. */}
        <span
          aria-hidden
          className="absolute top-2 h-12 w-[52px] rounded-full transition-[left] duration-[420ms] ease-[var(--sw-ease-atelier)]"
          style={{ left: `calc(${(shown * 100) / TABS.length}% + (${100 / TABS.length}% - 52px) / 2)`, background: onDark ? 'rgba(255,255,255,.14)' : 'color-mix(in srgb, var(--sw-ink) 6%, transparent)' }}
        />
        {TABS.map((tab, k) => {
          const sel = k === shown;
          const fg = onDark ? (sel ? '#fff' : 'rgba(255,255,255,.6)') : sel ? 'var(--sw-ink)' : 'var(--sw-muted)';
          return (
            <NavLink
              key={tab.href}
              href={tab.href}
              aria-current={k === i ? 'page' : undefined}
              aria-label={[k === 3 && bag > 0 ? `${t(tab.key)}, ${bag} items` : t(tab.key), k === 4 && unread > 0 ? t('notifications.unreadCount', { count: unread }) : ''].filter(Boolean).join(', ')}
              // Full prefetch + the router cache (next.config staleTimes): switching tabs needs no server round trip.
              prefetch
              scroll={false}
              onClick={() => {
                if (k === i) {
                  setTapped(null);
                  window.scrollTo({ top: 0, behavior: 'smooth' });
                  return;
                }
                restoreTabScroll(tab.href);
                setTapped({ on: pathname, k });
              }}
              className="relative z-10 flex flex-1 flex-col items-center justify-center"
            >
              <span className="relative transition-transform duration-[240ms] ease-[var(--sw-ease-atelier)]" style={{ transform: sel ? 'scale(1.08)' : 'none', color: fg }}>
                <LinkPendingIcon icon={<Icon icon={tab.icon} size={22} />} />
                {k === 3 && <Badge n={bag} className="-right-2 -top-1" />}
                {k === 4 && <Dot on={unread > 0} className="-right-[3px] -top-px" />}
              </span>
              {/* Every tab is labelled — the same words as the app's bar and the desktop top bar. */}
              <span aria-hidden className="mt-[3px] max-w-full truncate text-[10.5px] leading-[1.2] tracking-[0.01em] transition-colors duration-[240ms]" style={{ color: fg, fontWeight: sel ? 700 : 500 }}>
                {t(tab.key)}
              </span>
            </NavLink>
          );
        })}
      </div>
    </nav>
  );
}

/** Tablet / desktop: the same five destinations (labelled) in a frosted top bar, plus wishlist and the categories menu. */
/**
 * True after [ms] without pointer movement, key presses or focus changes (Discover's desktop top bar hides then and
 * comes back on any of them). Always false when [on] is false.
 */
function useIdle(on: boolean, ms: number) {
  const [idle, setIdle] = useState(false);
  useEffect(() => {
    if (!on) return;
    let timer: ReturnType<typeof setTimeout>;
    const arm = () => {
      clearTimeout(timer);
      // Never hide while focus or the categories menu is inside the bar.
      timer = setTimeout(() => {
        if (window.matchMedia('(min-width: 1024px)').matches && !document.activeElement?.closest('header') && !document.querySelector('[data-categories-button][aria-expanded="true"]')) setIdle(true);
        else arm();
      }, ms);
    };
    const wake = () => {
      setIdle(false);
      arm();
    };
    arm();
    // Mouse movement or focus brings it back (arrow keys and M / F drive the video and leave it hidden).
    const evs = ['pointermove', 'pointerdown', 'focusin'] as const;
    evs.forEach((e) => window.addEventListener(e, wake, { passive: true }));
    return () => {
      clearTimeout(timer);
      evs.forEach((e) => window.removeEventListener(e, wake));
    };
  }, [on, ms]);
  return on && idle;
}

export function TopBar() {
  const t = useT();
  const pathname = usePathname();
  // Every page — Discover included — follows the shopper's theme.
  const dark = false;
  const i = tabIndex(pathname);
  const bag = int(useCart().data, 'itemCount');
  const wish = useWishlist().data?.size ?? 0;
  const unread = useUnread();
  const { signedIn } = useSession();
  const brand = useBrand();
  const fg = dark ? '#F5F2EC' : 'var(--sw-ink)';
  const theatre = pathname === '/discover';
  const idle = useIdle(theatre, 2000);
  return (
    <header
      data-theme={dark ? 'dark' : undefined}
      data-theatre={theatre || undefined}
      data-idle={(theatre && idle) || undefined}
      className="sticky top-0 z-40 hidden border-b backdrop-blur-xl md:block"
      style={{ background: dark ? 'rgba(14,14,16,.72)' : `color-mix(in srgb, var(--sw-canvas) ${theatre ? 72 : 88}%, transparent)`, borderColor: dark ? 'rgba(255,255,255,.08)' : 'var(--sw-hairline)', WebkitBackdropFilter: 'blur(20px)' }}
    >
      <div className="sw-container flex h-16 items-center gap-6">
        <NavLink href="/" className="t-wordmark flex shrink-0 items-center gap-[10px]" style={{ color: fg }} aria-label={`${brand.name} home`}>
          <BrandLogo />
          <BrandWordmark />
        </NavLink>
        <nav aria-label="Main" className="relative mx-auto flex items-center rounded-full p-1" style={{ background: dark ? 'rgba(255,255,255,.06)' : 'color-mix(in srgb, var(--sw-ink) 4%, transparent)' }}>
          {TABS.map((tab, k) => {
            const sel = k === i;
            return (
              <NavLink
                key={tab.href}
                href={tab.href}
                aria-current={sel ? 'page' : undefined}
                className={cn('t-title-s relative flex h-10 items-center gap-1.5 rounded-full px-3 transition-colors duration-[240ms] lg:gap-2 lg:px-5', sel ? 'shadow-[0_1px_2px_rgba(0,0,0,.06)]' : 'hover:opacity-100')}
                style={{ background: sel ? (dark ? 'rgba(255,255,255,.14)' : 'var(--sw-surface)') : 'transparent', color: sel ? fg : dark ? 'rgba(245,242,236,.65)' : 'var(--sw-muted)' }}
              >
                <span className="relative">
                  <LinkPendingIcon icon={<Icon icon={tab.icon} size={18} />} size="xs" />
                  {k === 3 && <Badge n={bag} className="-right-2.5 -top-1.5" />}
                  {k === 4 && <Dot on={unread > 0} className="-right-1 -top-0.5" />}
                </span>
                <span>{t(tab.key)}</span>
                {k === 4 && unread > 0 && <span className="sr-only">, {t('notifications.unreadCount', { count: unread })}</span>}
              </NavLink>
            );
          })}
        </nav>
        <div className="flex shrink-0 items-center gap-1" style={{ color: fg }}>
          <NavLink href={signedIn ? '/wishlist' : `/welcome?return=1&from=${encodeURIComponent('/wishlist')}`} aria-label={t('profile.wishlist')} className="relative flex size-10 items-center justify-center rounded-full hover:bg-[color-mix(in_srgb,currentColor_8%,transparent)]">
            <LinkPendingIcon icon={<Icon icon={Ic.heart} size={20} />} />
            <Badge n={wish} className="right-0.5 top-0.5" />
          </NavLink>
          <CategoriesMenuButton variant="desktop" />
        </div>
      </div>
    </header>
  );
}

/** Mobile app bar for pushed pages: back button + serif title (+ actions). Hidden chrome on desktop is the TopBar. */
export function AppBar({ title, onBack, actions, className, titleClass = 't-display-s', sticky = true }: { title?: ReactNode; onBack?: () => unknown; actions?: ReactNode; className?: string; titleClass?: string; sticky?: boolean }) {
  const t = useT();
  const [pending, run] = usePending();
  return (
    <div className={cn('z-30 flex h-14 items-center gap-1 bg-[color-mix(in_srgb,var(--sw-canvas)_94%,transparent)] px-1 backdrop-blur-md md:h-auto md:bg-transparent md:px-0 md:pt-8 md:backdrop-blur-none', sticky && 'sticky top-0 md:static', className)}>
      {onBack && (
        <button type="button" onClick={() => void run(onBack)} disabled={pending} aria-busy={pending || undefined} aria-label={t('common.back')} className="flex size-11 shrink-0 items-center justify-center rounded-full hover:bg-[color-mix(in_srgb,var(--sw-ink)_6%,transparent)] md:-ml-3">
          <PendingSwap pending={pending}>
            <Icon icon={Ic.arrowLeft} size={22} />
          </PendingSwap>
        </button>
      )}
      <div className={cn('min-w-0 flex-1 truncate', titleClass, !onBack && 'pl-4 md:pl-0')}>{title}</div>
      {actions && <div className="flex shrink-0 items-center gap-1 pr-1 md:pr-0">{actions}</div>}
    </div>
  );
}
