'use client';

import { useEffect, useRef, useState } from 'react';
import { usePathname } from 'next/navigation';
import { categoryIcon, Ic, Icon } from '@/components/ui/icons';
import { cn } from '@/components/ui/cn';
import { LinkPendingIcon, NavLink } from '@/components/ui/nav-link';
import { openSheet } from '@/components/ui/overlay';
import { PLink } from '@/components/ui/plink';
import { SwImage } from '@/components/ui/sw-image';
import { useT } from '@/lib/hooks';
import { flag, list, obj, str, strN, type Json } from '@/lib/json';

/** Quick filters above the grid (same keys and route params as the app). */
export const QUICK: Record<string, { label: string; icon: typeof Ic.sparkles; params: Record<string, string> }> = {
  new_in: { label: 'category.quick.new_in', icon: Ic.sparkles, params: { isNew: '1', sort: 'newest' } },
  best_sellers: { label: 'category.quick.best_sellers', icon: Ic.flame, params: { sort: 'popular' } },
  sale: { label: 'category.quick.sale', icon: Ic.tag, params: { onSale: '1' } },
};

export const DEFAULT_QUICK = ['new_in', 'best_sellers', 'sale'];

/** `/c/<slug>?title=…&…params` — the category list (the app's `/c/:slug`). */
export function categoryHref(slug: string, title: string, params: Record<string, string> = {}) {
  return `/c/${encodeURIComponent(slug)}?${new URLSearchParams({ title, ...params }).toString()}`;
}

/** A navigation finished (the list rendered): take the sheet away underneath it, so Home never flashes. */
function useCloseOnNavigate(close: () => void) {
  const pathname = usePathname();
  const first = useRef(pathname);
  useEffect(() => {
    if (pathname !== first.current) close();
  }, [pathname, close]);
}

/**
 * A category's subcategories: 3-column grid (4 from tablet up), quick filters, "View all <Category> →"; nested levels
 * slide in place with a back chevron. Phones: the bottom sheet; tablet / desktop: a drawer gliding in from the right
 * (the side the Categories button sits on), with a breadcrumb trail and "View all" pinned to its foot.
 */
export function openCategoryDrawer(category: Json, quickFilters: string[] = DEFAULT_QUICK, opts: { toMain?: () => void } = {}) {
  return openSheet<void>((close) => <CategoryDrawer root={category} quickFilters={quickFilters} close={() => close()} toMain={opts.toMain ?? openCategoriesMenu} />, { wide: true, side: true });
}

/** Asks the visible Categories button (phone header / desktop top bar) to open the main categories menu. */
export const OPEN_CATEGORIES_EVENT = 'sw:open-categories-menu';
function openCategoriesMenu() {
  window.dispatchEvent(new Event(OPEN_CATEGORIES_EVENT));
}

function CategoryDrawer({ root, quickFilters, close, toMain }: { root: Json; quickFilters: string[]; close: () => void; toMain: () => void }) {
  const t = useT();
  const [path, setPath] = useState<Json[]>([root]);
  const [dir, setDir] = useState<'fwd' | 'back'>('fwd');
  useCloseOnNavigate(close);
  const here = path[path.length - 1]!;
  const name = str(here, 'name');
  const icon = [...path].reverse().map((c) => strN(c, 'icon')).find(Boolean) ?? null;
  const kids = list(here, 'children');
  // Back to the main categories: the drawer glides out while the menu (or the list it came from) comes back.
  const main = () => {
    close();
    toMain();
  };
  const up = () => {
    if (path.length < 2) return main();
    setDir('back');
    setPath((p) => p.slice(0, -1));
  };
  const down = (c: Json) => {
    setDir('fwd');
    setPath((p) => [...p, c]);
  };
  const jump = (depth: number) => {
    setDir('back');
    setPath((p) => p.slice(0, depth + 1));
  };
  return (
    <div
      role="group"
      aria-label={name}
      className="md:flex md:min-h-full md:flex-col"
      onKeyDown={(e) => {
        // Backspace / Alt+← go up a level first, as Android back does in the app.
        if (e.key === 'Backspace' || (e.altKey && e.key === 'ArrowLeft')) {
          e.preventDefault();
          up();
        }
      }}
    >
      {/* Desktop drawer: where you are, every level clickable. */}
      <nav aria-label={t('category.subcategories', { name: str(root, 'name') })} className="hidden min-h-5 items-center gap-1.5 px-8 pb-1 md:flex">
        <button type="button" onClick={main} className="t-label-s text-accent underline-offset-4 hover:underline">
          {t('header.categories')}
        </button>
        {path.map((c, i) => (
          <span key={str(c, 'id')} className="flex min-w-0 items-center gap-1.5" style={{ animation: 'sw-fade-in 240ms both' }}>
            <Icon icon={Ic.chevronRight} size={12} className="shrink-0 text-muted" />
            {i < path.length - 1 ? (
              <button type="button" onClick={() => jump(i)} className="t-label-s truncate text-muted underline-offset-4 transition-colors hover:text-ink hover:underline">
                {str(c, 'name')}
              </button>
            ) : (
              <span className="t-label-s truncate text-ink" aria-current="page">{str(c, 'name')}</span>
            )}
          </span>
        ))}
      </nav>
      <div className="flex items-center gap-1 px-2 pb-1 md:px-6 md:pb-2">
        {/* Always a way back: up a level, or — at the top — to the main categories. */}
        <button type="button" onClick={up} aria-label={path.length > 1 ? t('common.back') : `${t('common.back')}: ${t('header.categories')}`} title={path.length > 1 ? undefined : t('header.categories')} className="flex size-11 shrink-0 items-center justify-center rounded-full hover:bg-[color-mix(in_srgb,var(--sw-ink)_6%,transparent)]">
          <Icon icon={Ic.chevronLeft} size={22} />
        </button>
        <h2 key={name} className="t-display-s md:t-display-m min-w-0 flex-1 truncate text-ink" style={{ animation: 'sw-fade-in 240ms both' }}>
          {name}
        </h2>
        <button type="button" onClick={close} aria-label={t('common.close')} className="flex size-11 items-center justify-center rounded-full hover:bg-[color-mix(in_srgb,var(--sw-ink)_6%,transparent)]">
          <Icon icon={Ic.x} size={22} />
        </button>
      </div>
      <div key={str(here, 'id')} className={cn(dir === 'fwd' ? 'sw-level-fwd' : 'sw-level-back', 'md:flex-1')}>
        {quickFilters.some((k) => QUICK[k]) && (
          <div className="scrollbar-none flex gap-2 overflow-x-auto px-5 py-3 md:flex-wrap md:px-8 md:pb-5">
            {quickFilters.filter((k) => QUICK[k]).map((k) => {
              const q = QUICK[k]!;
              return (
                <NavLink
                  key={k}
                  href={categoryHref(str(here, 'slug'), `${t(q.label)} · ${name}`, q.params)}
                  className="press inline-flex min-h-10 shrink-0 items-center gap-2 rounded-full border border-hairline bg-surface px-4 py-2 text-ink hover:border-[color-mix(in_srgb,var(--sw-ink)_35%,transparent)]"
                >
                  <LinkPendingIcon icon={<Icon icon={q.icon} size={18} />} size="xs" />
                  <span className="t-title-s whitespace-nowrap" style={{ fontWeight: 500 }}>{t(q.label)}</span>
                </NavLink>
              );
            })}
          </div>
        )}
        <p className="t-label-s hidden px-8 pb-3 text-muted md:block">{t('category.subcategories', { name })}</p>
        <ul className="grid grid-cols-3 gap-x-3 gap-y-4 px-5 pb-2 pt-1 md:gap-x-4 md:gap-y-6 md:px-8 md:pb-8">
          {kids.map((c, i) => (
            <li key={str(c, 'id')} style={{ animation: `sw-reveal 420ms var(--sw-ease-atelier) ${120 + Math.min(i, 11) * 35}ms both`, ['--rise' as string]: '10px' }}>
              <Tile category={c} icon={strN(c, 'icon') ?? icon} onDown={down} />
            </li>
          ))}
        </ul>
      </div>
      {/* Pinned to the drawer's foot on desktop, the tiles scrolling beneath it. */}
      <div className="px-5 pb-5 pt-3 md:sticky md:bottom-0 md:border-t md:border-hairline md:bg-surface md:px-8 md:pb-8 md:pt-5">
        <NavLink
          href={categoryHref(str(here, 'slug'), name)}
          className="press group/all flex h-[52px] w-full items-center justify-center gap-2 rounded-sm bg-ink text-on-ink transition-opacity hover:opacity-90"
        >
          <span className="t-title-m">{t('category.viewAll', { name })}</span>
          <span className="transition-transform duration-300 ease-[var(--sw-ease-atelier)] group-hover/all:translate-x-1">
            <LinkPendingIcon icon={<Icon icon={Ic.arrowRight} size={18} />} size="xs" />
          </span>
        </NavLink>
      </div>
    </div>
  );
}

function TileFace({ category, icon }: { category: Json; icon: string | null }) {
  const more = flag(category, 'hasChildren');
  return (
    <>
      <span className="relative block overflow-hidden rounded-md">
        {obj(category, 'image') ? (
          <span className="block transition-transform duration-500 ease-[var(--sw-ease-atelier)] group-hover/tile:scale-[1.05]">
            <SwImage media={obj(category, 'image')} aspect={1} rounded="rounded-md" sizes="(min-width:768px) 160px, 30vw" />
          </span>
        ) : (
          <span className="flex aspect-square items-center justify-center rounded-md bg-blush text-ink transition-colors duration-300 group-hover/tile:bg-[color-mix(in_srgb,var(--sw-blush)_70%,var(--sw-accent))]">
            <Icon icon={categoryIcon(icon)} size={26} />
          </span>
        )}
        {more && (
          <span className="absolute bottom-1.5 right-1.5 flex size-5 items-center justify-center rounded-full text-ink" style={{ background: 'color-mix(in srgb, var(--sw-surface) 92%, transparent)' }}>
            <Icon icon={Ic.chevronRight} size={12} />
          </span>
        )}
      </span>
      <span className="t-caption mt-2 block truncate text-center font-semibold text-ink underline-offset-4 group-hover/tile:underline md:text-[13px]">{str(category, 'name')}</span>
    </>
  );
}

/** Drawer tile: 1:1 photo (or the icon on blush) and the name; › when there is a level below. */
function Tile({ category, icon, onDown }: { category: Json; icon: string | null; onDown: (c: Json) => void }) {
  const t = useT();
  if (flag(category, 'hasChildren'))
    return (
      <button type="button" onClick={() => onDown(category)} aria-label={t('category.subcategories', { name: str(category, 'name') })} className="press group/tile block w-full">
        <TileFace category={category} icon={icon} />
      </button>
    );
  return (
    <PLink href={categoryHref(str(category, 'slug'), str(category, 'name'))} label={str(category, 'name')} className="group/tile block">
      <TileFace category={category} icon={icon} />
    </PLink>
  );
}

/* ------------------------------------------------------------------ all categories */

/** The whole tree: roots as section headers ("View all" on the right), children as rows (› opens the drawer). */
export function openAllCategories(roots: Json[], quickFilters: string[] = DEFAULT_QUICK, title = 'All categories') {
  return openSheet<void>((close) => <AllCategories roots={roots} quickFilters={quickFilters} close={() => close()} />, { title, expand: true, side: true });
}

function AllCategories({ roots, quickFilters, close }: { roots: Json[]; quickFilters: string[]; close: () => void }) {
  const t = useT();
  useCloseOnNavigate(close);
  return (
    <div className="pb-6">
      {roots.map((r) => {
        const kids = list(r, 'children');
        return (
          <section key={str(r, 'id')} aria-label={str(r, 'name')} className="border-b border-hairline last:border-0">
            <div className="flex items-center px-5 pb-1 pt-5 md:px-8">
              <h3 className="t-label flex-1 text-muted">{str(r, 'name')}</h3>
              <NavLink href={categoryHref(str(r, 'slug'), str(r, 'name'))} className="t-label-s inline-flex items-center gap-1 text-ink underline">
                {t('common.viewAll')}
                <LinkPendingIcon icon={<Icon icon={Ic.chevronRight} size={14} />} size="xs" />
              </NavLink>
            </div>
            {(kids.length ? kids : [r]).map((k) => (
              <MenuRowLike key={str(k, 'id')} category={k} icon={strN(k, 'icon') ?? strN(r, 'icon')} quickFilters={quickFilters} />
            ))}
          </section>
        );
      })}
    </div>
  );
}

function MenuRowLike({ category: c, icon, quickFilters }: { category: Json; icon: string | null; quickFilters: string[] }) {
  const t = useT();
  const cls = 'flex h-[52px] w-full items-center gap-4 pl-[22px] pr-5 text-left transition-colors hover:bg-[color-mix(in_srgb,var(--sw-ink)_4%,transparent)] active:bg-[color-mix(in_srgb,var(--sw-ink)_6%,transparent)]';
  const label = <span className="t-body-l min-w-0 flex-1 truncate text-ink" style={{ fontSize: 17, fontWeight: 500 }}>{str(c, 'name')}</span>;
  if (flag(c, 'hasChildren'))
    return (
      <button type="button" className={cls} aria-label={`${str(c, 'name')}, ${t('menu.hasSubcategories')}`} onClick={() => void openCategoryDrawer(c, quickFilters, { toMain: () => {} })}>
        <Icon icon={categoryIcon(icon)} size={24} />
        {label}
        <Icon icon={Ic.chevronRight} size={16} className="text-muted" />
      </button>
    );
  return (
    <NavLink href={categoryHref(str(c, 'slug'), str(c, 'name'))} className={cls}>
      <LinkPendingIcon icon={<Icon icon={categoryIcon(icon)} size={24} />} size="md" />
      {label}
    </NavLink>
  );
}
