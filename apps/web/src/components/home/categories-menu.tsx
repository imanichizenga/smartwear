'use client';

import { useCallback, useEffect, useId, useLayoutEffect, useRef, useState, type KeyboardEvent as ReactKeyboardEvent } from 'react';
import { createPortal } from 'react-dom';
import { usePathname } from 'next/navigation';
import { useQueryClient } from '@tanstack/react-query';
import { ALoader } from '@/components/ui/aloader';
import { cn } from '@/components/ui/cn';
import { categoryIcon, Ic, Icon } from '@/components/ui/icons';
import { LinkPendingIcon, NavLink } from '@/components/ui/nav-link';
import { api } from '@/lib/api';
import { useT } from '@/lib/hooks';
import { flag, list, str, strN, type Json } from '@/lib/json';
import { categoryHref, DEFAULT_QUICK, OPEN_CATEGORIES_EVENT, openAllCategories, openCategoryDrawer } from './category-drawer';
import { trackFunnel } from '@/lib/funnel';

const HINT_KEY = 'sw.categoriesHintSeen';
const OPENED_KEY = 'sw.categoriesOpened';
const SESSIONS_KEY = 'sw.categoriesSessions';
const MAX_NUDGES = 3;
/** Nudges shown this visit (module state: survives Home remounting while the tab is open). */
const nudges = { count: 0 };

/* ------------------------------------------------------------------ data */

type Entry = { kind: 'category'; category: Json } | { kind: 'link'; key: string };
type Group = { label: string | null; entries: Entry[] };
export type MenuData = { groups: Group[]; roots: Json[]; quick: string[] };

const DEPARTMENTS = ['women', 'men', 'kids'];

function defaultGroups(roots: Json[]): Group[] {
  const dept = DEPARTMENTS.flatMap((d) => roots.filter((r) => str(r, 'slug').toLowerCase() === d));
  const other = roots.filter((r) => !DEPARTMENTS.includes(str(r, 'slug').toLowerCase()));
  return [
    ...(dept.length ? [{ label: null, entries: dept.map((c) => ({ kind: 'category', category: c }) as Entry) }] : []),
    ...(other.length ? [{ label: null, entries: other.map((c) => ({ kind: 'category', category: c }) as Entry) }] : []),
    { label: null, entries: ['new_in', 'sale', 'all_categories'].map((key) => ({ kind: 'link', key }) as Entry) },
  ];
}

/** The Home payload's `category_bar` section (`menuGroups`, or its items grouped by default); null without one. */
export function menuFromHome(home: Json | undefined | null): MenuData | null {
  const bar = list(home, 'sections').find((s) => str(s, 'type') === 'category_bar');
  if (!bar) return null;
  const quick = Array.isArray(bar.quickFilters) ? (bar.quickFilters as string[]) : DEFAULT_QUICK;
  const groups = list(bar, 'menuGroups');
  return {
    roots: list(bar, 'items'),
    quick,
    groups: groups.length
      ? groups.map((g) => ({ label: strN(g, 'label'), entries: list(g, 'items').map((e) => (str(e, 'kind') === 'link' ? { kind: 'link', key: str(e, 'key') } : { kind: 'category', category: e }) as Entry) }))
      : defaultGroups(list(bar, 'items')),
  };
}

/** `/categories` tree → the bar's node shape (empty categories out, single-child pass-through levels skipped). */
function barNode(n: Json): Json {
  const live = (x: Json) => list(x, 'children').filter((c) => typeof c.productCount !== 'number' || (c.productCount as number) > 0);
  let kids = live(n);
  while (kids.length === 1 && live(kids[0]!).length) kids = live(kids[0]!);
  const out = kids.map(barNode);
  return { ...n, hasChildren: out.length > 0, childCount: out.length, children: out };
}
const fromCategories = (cats: Json[]): MenuData => {
  const roots = cats.filter((r) => typeof r.productCount !== 'number' || (r.productCount as number) > 0).map(barNode);
  return { roots, quick: DEFAULT_QUICK, groups: defaultGroups(roots) };
};

const LINKS: Record<string, { label: string; icon: typeof Ic.sparkles; params?: Record<string, string> }> = {
  new_in: { label: 'menu.new_in', icon: Ic.sparkles, params: { isNew: '1', sort: 'newest' } },
  sale: { label: 'menu.sale', icon: Ic.tag, params: { onSale: '1' } },
  all_categories: { label: 'menu.all_categories', icon: Ic.layoutGrid },
};

/* ------------------------------------------------------------------ hanger glyph */

/** Hanger at the app's Lucide-300 weight, with a 9 px ⌄ caret bottom-right in the same 44 px box. */
export function HangerIcon({ size = 22 }: { size?: number }) {
  return (
    <svg width={size} height={size} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeLinecap="round" strokeLinejoin="round" strokeWidth={1.5} aria-hidden overflow="visible">
      {/* Swings from the top of the hook (the fill-box's top centre). */}
      <g className="sw-hanger-swing">
        <path d="M9.5 5.5a2.5 2.5 0 1 1 2.5 2.5v1.6" />
        <path d="M12 9.6 21.2 16.1Q22.6 17.4 20.6 17.6H3.4Q1.4 17.4 2.8 16.1Z" />
      </g>
    </svg>
  );
}

/* ------------------------------------------------------------------ button */

/** Counts browser sessions (once per tab session); true when the one-time hint should show now. */
function hintDue(): boolean {
  if (localStorage.getItem(HINT_KEY) || localStorage.getItem(OPENED_KEY) === '1') return false;
  if (!sessionStorage.getItem(SESSIONS_KEY)) {
    sessionStorage.setItem(SESSIONS_KEY, '1');
    localStorage.setItem(SESSIONS_KEY, String(Number(localStorage.getItem(SESSIONS_KEY) || 0) + 1));
  }
  return Number(localStorage.getItem(SESSIONS_KEY) || 0) > 2;
}

/**
 * The Home header action where the bell was (phone header; on desktop the top bar): a hanger labelled
 * "Categories" — under the icon on phones (the tab-bar label style), beside it on desktop (the nav-pill style) —
 * that opens the floating categories menu: a popover on phones, a dropdown under the button on desktop. Click to
 * open (never on hover); Enter/Space work; while open the hanger morphs to an ink × and the label reads "Close".
 * The nudge swings the hanger while the wordmark's moving gold sweeps across the label (Reduce Motion: one opacity
 * pulse of the label).
 */
export function CategoriesMenuButton({ variant = 'phone' }: { variant?: 'phone' | 'desktop' }) {
  const t = useT();
  const qc = useQueryClient();
  const btn = useRef<HTMLButtonElement>(null);
  const [data, setData] = useState<MenuData | null>(null);
  const [open, setOpen] = useState(false);
  useEffect(() => {
    if (open) trackFunnel('categories_menu_opened');
  }, [open]);
  const [waiting, setWaiting] = useState(false);
  const [hint, setHint] = useState(false);
  const [nudge, setNudge] = useState<'loud' | 'quiet' | null>(null);
  const pathname = usePathname();
  const menuId = useId();

  // The nudge (same as the app): up to 3 swings per visit, 2.2 s after Home appears then every 10 s while it stays
  // in view, until the menu has been opened once; afterwards one quiet swing per visit. Only on Home.
  useEffect(() => {
    if (pathname !== '/') return;
    let opened = false;
    try {
      opened = localStorage.getItem(OPENED_KEY) === '1';
    } catch {
      /* private mode */
    }
    const limit = opened ? 1 : MAX_NUDGES;
    let timer: ReturnType<typeof setTimeout>;
    let end: ReturnType<typeof setTimeout>;
    const run = () => {
      const el = btn.current;
      const r = el?.getBoundingClientRect();
      const visible = !!r && r.width > 0 && r.bottom > 0 && r.top < window.innerHeight && document.visibilityState === 'visible';
      if (nudges.count >= limit) return;
      if (visible && el?.getAttribute('aria-expanded') !== 'true' && !document.querySelector('[data-sheet-open], [role="dialog"]')) {
        nudges.count++;
        setNudge(opened ? 'quiet' : 'loud');
        end = setTimeout(() => setNudge(null), 1600);
      }
      if (nudges.count < limit) timer = setTimeout(run, 10_000);
    };
    // This effect runs before the hint's: no hint key yet = the hint is about to show, so the first nudge waits.
    let hintComing = false;
    try {
      hintComing = variant === 'phone' && hintDue();
    } catch {
      /* private mode */
    }
    timer = setTimeout(run, hintComing ? 5000 : 2200);
    return () => {
      clearTimeout(timer);
      clearTimeout(end);
    };
  }, [pathname, variant]);

  // One-time hint: "Categories are here", 4 s or any tap — only for someone who still hasn't opened the menu after
  // two sessions (the label explains the button for everyone else).
  useEffect(() => {
    if (variant !== 'phone') return;
    try {
      if (!hintDue()) return;
      localStorage.setItem(HINT_KEY, '1');
    } catch {
      return;
    }
    const show = setTimeout(() => setHint(true), 600);
    const hide = setTimeout(() => setHint(false), 4600);
    const off = () => setHint(false);
    window.addEventListener('pointerdown', off, { once: true });
    return () => {
      clearTimeout(show);
      clearTimeout(hide);
      window.removeEventListener('pointerdown', off);
    };
  }, [variant]);

  const load = useCallback(async (): Promise<MenuData | null> => {
    for (const [, h] of qc.getQueriesData<Json>({ queryKey: ['home'] })) {
      const m = menuFromHome(h);
      if (m) return m;
    }
    const cats = qc.getQueryData<Json[]>(['categories']);
    if (cats) return fromCategories(cats);
    // Neither is ready: the hanger becomes our loader until the tree arrives.
    setWaiting(true);
    try {
      return fromCategories(await qc.fetchQuery({ queryKey: ['categories'], queryFn: async () => list(await api.get<Json>('/categories'), 'items'), staleTime: 5 * 60_000 }));
    } catch {
      return null;
    } finally {
      setWaiting(false);
    }
  }, [qc]);

  const toggle = async () => {
    setHint(false);
    setNudge(null);
    nudges.count = MAX_NUDGES; // convinced: no more nudging this visit…
    try {
      localStorage.setItem(OPENED_KEY, '1'); // …and only a quiet swing on later visits
    } catch {
      /* private mode */
    }
    if (open) return setOpen(false);
    if (waiting) return;
    const m = await load();
    if (!m) return;
    setData(m);
    setOpen(true);
  };

  // "Back to categories" from a category drawer: the visible button (phone header or desktop top bar) reopens the menu.
  useEffect(() => {
    const show = async () => {
      const r = btn.current?.getBoundingClientRect();
      if (!r || r.width === 0 || r.height === 0) return;
      const m = data ?? (await load());
      if (!m) return;
      setData(m);
      setOpen(true);
    };
    const on = () => void show();
    window.addEventListener(OPEN_CATEGORIES_EVENT, on);
    return () => window.removeEventListener(OPEN_CATEGORIES_EVENT, on);
  }, [data, load]);

  const close = useCallback((focusButton = true) => {
    setOpen(false);
    if (focusButton) btn.current?.focus();
  }, []);

  return (
    <>
      <button
        ref={btn}
        type="button"
        aria-label={t('menu.categories')}
        aria-haspopup="menu"
        aria-expanded={open}
        aria-controls={open ? menuId : undefined}
        aria-busy={waiting || undefined}
        onClick={() => void toggle()}
        className={cn(
          'sw-hanger-hover sw-hanger sw-press-dip relative z-[71] flex shrink-0 text-ink',
          variant === 'desktop'
            ? 't-title-s h-10 items-center gap-1.5 rounded-full pl-2 pr-3 hover:bg-[color-mix(in_srgb,currentColor_8%,transparent)]'
            : 'min-h-11 min-w-11 flex-col items-center justify-center px-1',
        )}
        data-open={open}
        data-nudge={!open && nudge ? nudge : undefined}
        data-variant={variant}
        data-categories-button
      >
        <span className="sw-hanger-icon relative flex size-7 items-center justify-center rounded-full">
          <span className="sw-hanger-halo absolute -inset-1.5 rounded-full" aria-hidden />
          <span className="sw-hanger-glyph absolute inset-0 flex items-center justify-center">{waiting ? <ALoader size="xs" /> : <HangerIcon size={22} />}</span>
          <span className="sw-hanger-x absolute inset-0 flex items-center justify-center rounded-full bg-ink text-on-ink">
            <Icon icon={Ic.x} size={16} />
          </span>
        </span>
        <span className={cn('sw-hanger-label grid whitespace-nowrap', variant === 'phone' && 'sw-header-label mt-0.5')} aria-hidden data-categories-label>
          <span className="sw-hanger-label-a" data-on={!open}>
            {t('header.categories')}
          </span>
          <span className="sw-hanger-label-b" data-on={open}>
            {t('header.close')}
          </span>
        </span>
        {hint && (
          <span role="status" className="pointer-events-none absolute right-0 top-full z-[72] mt-1 flex flex-col items-end" style={{ animation: 'sw-fade-in 240ms both' }}>
            <svg width="12" height="6" viewBox="0 0 12 6" className="mr-4 text-ink" aria-hidden>
              <path d="M0 6 6 0l6 6Z" fill="currentColor" />
            </svg>
            <span className="t-caption whitespace-nowrap rounded-sm bg-ink px-3 py-2 font-semibold text-on-ink">{t('menu.hint')}</span>
          </span>
        )}
      </button>
      {open && data && <CategoriesMenu id={menuId} data={data} anchor={btn} variant={variant} onClose={close} />}
    </>
  );
}

/* ------------------------------------------------------------------ the floating menu */

function CategoriesMenu({ id, data, anchor, variant, onClose }: { id: string; data: MenuData; anchor: React.RefObject<HTMLButtonElement | null>; variant: 'phone' | 'desktop'; onClose: (focusButton?: boolean) => void }) {
  const t = useT();
  const pathname = usePathname();
  const startPath = useRef(pathname);
  const card = useRef<HTMLDivElement>(null);
  const scroller = useRef<HTMLDivElement>(null);
  const [pos, setPos] = useState<{ top: number; right: number; header: number } | null>(null);
  const [state, setState] = useState<'enter' | 'open' | 'closing'>('enter');
  const [pending, setPending] = useState<string | null>(null);
  const [fade, setFade] = useState(false);

  // Under the button, right edges aligned (≥ 12 px from the screen edge), 8 px below the header.
  useLayoutEffect(() => {
    const place = () => {
      const r = anchor.current?.getBoundingClientRect();
      if (!r) return;
      const header = r.top + r.height / 2 + (variant === 'desktop' ? 32 : 30);
      setPos({ top: header + 8, right: Math.max(12, window.innerWidth - r.right), header });
    };
    place();
    window.addEventListener('resize', place);
    return () => window.removeEventListener('resize', place);
  }, [anchor, variant]);

  useEffect(() => {
    const r = requestAnimationFrame(() => setState('open'));
    return () => cancelAnimationFrame(r);
  }, []);

  const dismiss = useCallback(
    (focusButton = true) => {
      setState('closing');
      setTimeout(() => onClose(focusButton), 140);
    },
    [onClose],
  );

  // Focus moves to the first row on open.
  useEffect(() => {
    if (state !== 'open') return;
    if (!card.current?.contains(document.activeElement)) card.current?.querySelector<HTMLElement>('[role="menuitem"]')?.focus({ preventScroll: true });
    const s = scroller.current;
    if (s) setFade(s.scrollHeight - s.clientHeight - s.scrollTop > 1);
  }, [state]);

  // Overflowing: cut the card mid-row (not between rows) so the next row peeks out under the fade. Measured before
  // the first paint, so the card never resizes on screen.
  useLayoutEffect(() => {
    const s = scroller.current;
    if (!s) return;
    const limit = window.innerHeight * 0.7;
    s.style.maxHeight = `${limit}px`;
    if (s.scrollHeight <= limit) return;
    // offsetTop (relative to the card, which the scroller starts at) ignores the opening scale transform.
    const peek = [...s.querySelectorAll<HTMLElement>('[role="menuitem"]')].map((r) => r.offsetTop + r.offsetHeight * 0.55).filter((y) => y <= limit);
    if (peek.length) s.style.maxHeight = `${Math.round(peek[peek.length - 1]!)}px`;
  }, [pos]);

  // A route change (a leaf's list rendered) closes it, as the new page appears.
  useEffect(() => {
    if (pathname !== startPath.current) onClose(false);
  }, [pathname, onClose]);

  // Escape anywhere; the page starting to scroll closes it too.
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        e.preventDefault();
        dismiss();
      }
    };
    const onWheel = (e: WheelEvent) => {
      if (!card.current?.contains(e.target as Node)) dismiss(false);
    };
    window.addEventListener('keydown', onKey);
    window.addEventListener('wheel', onWheel, { passive: true });
    return () => {
      window.removeEventListener('keydown', onKey);
      window.removeEventListener('wheel', onWheel);
    };
  }, [dismiss]);

  const onKeyDown = (e: ReactKeyboardEvent) => {
    const items = [...(card.current?.querySelectorAll<HTMLElement>('[role="menuitem"]:not([aria-disabled="true"])') ?? [])];
    const i = items.indexOf(document.activeElement as HTMLElement);
    const go = (n: number) => {
      e.preventDefault();
      items[(n + items.length) % items.length]?.focus();
    };
    if (e.key === 'ArrowDown') go(i + 1);
    else if (e.key === 'ArrowUp') go(i - 1);
    else if (e.key === 'Home') go(0);
    else if (e.key === 'End') go(items.length - 1);
    else if (e.key === 'Tab') {
      // Tab moves through the rows; leaving the last (or first) closes the menu and returns to the button.
      if ((!e.shiftKey && i === items.length - 1) || (e.shiftKey && i === 0)) {
        e.preventDefault();
        dismiss();
      }
    }
  };

  if (!pos || typeof document === 'undefined') return null;
  const width = variant === 'desktop' ? 300 : Math.min(Math.max(260, Math.round(window.innerWidth * 0.74)), 320, window.innerWidth - 24);
  let index = 0;

  const row = (e: Entry) => {
    const n = index++;
    const delay = { ['--d' as string]: `${Math.min(n, 8) * 15}ms` };
    const rowId = e.kind === 'category' ? str(e.category, 'id') : `link:${e.key}`;
    const disabled = pending != null && pending !== rowId;
    const cls = cn(
      'sw-menu-row flex h-[52px] w-full items-center gap-4 pl-[22px] pr-5 text-left text-ink outline-none transition-colors',
      'hover:bg-[color-mix(in_srgb,var(--sw-ink)_4%,transparent)] focus-visible:bg-[color-mix(in_srgb,var(--sw-ink)_6%,transparent)] active:bg-[color-mix(in_srgb,var(--sw-ink)_5%,transparent)]',
      pending === rowId && 'bg-[color-mix(in_srgb,var(--sw-ink)_5%,transparent)]',
      disabled && 'pointer-events-none opacity-50',
    );
    const label = (text: string) => (
      <span className="min-w-0 flex-1 truncate" style={{ fontSize: 17, lineHeight: '24px', fontWeight: 500 }}>
        {text}
      </span>
    );
    if (e.kind === 'category') {
      const c = e.category;
      const name = str(c, 'name');
      if (flag(c, 'hasChildren'))
        return (
          <button
            key={rowId}
            type="button"
            role="menuitem"
            aria-haspopup="dialog"
            aria-label={`${name}, ${t('menu.hasSubcategories')}`}
            aria-disabled={disabled || undefined}
            className={cls}
            style={delay}
            onClick={() => {
              // The menu fades out (140 ms) while the existing drawer rises: one motion.
              dismiss(false);
              void openCategoryDrawer(c, data.quick);
            }}
          >
            <Icon icon={categoryIcon(strN(c, 'icon'))} size={24} />
            {label(name)}
            <Icon icon={Ic.chevronRight} size={16} className="text-muted" />
          </button>
        );
      return (
        <NavLink key={rowId} href={categoryHref(str(c, 'slug'), name)} role="menuitem" aria-label={name} aria-disabled={disabled || undefined} className={cls} style={delay} onClick={() => setPending(rowId)}>
          <LinkPendingIcon icon={<Icon icon={categoryIcon(strN(c, 'icon'))} size={24} />} size="md" />
          {label(name)}
        </NavLink>
      );
    }
    const l = LINKS[e.key];
    if (!l) return null;
    if (e.key === 'all_categories')
      return (
        <button
          key={rowId}
          type="button"
          role="menuitem"
          aria-haspopup="dialog"
          aria-disabled={disabled || undefined}
          className={cls}
          style={delay}
          onClick={() => {
            dismiss(false);
            void openAllCategories(data.roots, data.quick, t('menu.allTitle'));
          }}
        >
          <Icon icon={l.icon} size={24} />
          {label(t(l.label))}
        </button>
      );
    return (
      <NavLink key={rowId} href={categoryHref('all', t(l.label), l.params)} role="menuitem" aria-disabled={disabled || undefined} className={cls} style={delay} onClick={() => setPending(rowId)}>
        <LinkPendingIcon icon={<Icon icon={l.icon} size={24} />} size="md" />
        {label(t(l.label))}
      </NavLink>
    );
  };

  return createPortal(
    <div className="fixed inset-0 z-[70]" style={{ pointerEvents: 'none' }}>
      {/* The page under the header dims a little; a tap or a touch-drag on it closes the menu. The header stays live. */}
      <div
        aria-hidden
        className="sw-menu-barrier absolute inset-x-0 bottom-0"
        data-state={state}
        style={{ top: pos.header, pointerEvents: 'auto' }}
        onClick={() => dismiss(false)}
        onTouchMove={() => dismiss(false)}
      />
      <div
        ref={card}
        id={id}
        role="menu"
        aria-label={t('menu.categories')}
        onKeyDown={onKeyDown}
        className="sw-menu absolute overflow-hidden rounded-lg"
        data-state={state}
        style={{ top: pos.top, right: pos.right, width, pointerEvents: 'auto' }}
      >
        <div
          ref={scroller}
          className="sw-menu-scroll overflow-y-auto overscroll-contain"
          data-fade={fade}
          onScroll={(e) => {
            const s = e.currentTarget;
            setFade(s.scrollHeight - s.clientHeight - s.scrollTop > 1);
          }}
        >
          <p className="t-label px-[22px] pb-1 pt-4 text-muted">{t('menu.shopByCategory')}</p>
          {data.groups.map((g, gi) => (
            <div key={gi} role="group" aria-label={g.label ?? undefined} className={cn(gi > 0 && 'mt-1 border-t border-hairline pt-1')}>
              {g.label && <p className="t-label-s px-[22px] pt-2 text-muted">{g.label}</p>}
              {g.entries.map(row)}
            </div>
          ))}
          <div className="h-2" />
        </div>
      </div>
    </div>,
    document.body,
  );
}
