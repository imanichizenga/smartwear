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
 * slide in place with a back chevron. Phones: the bottom sheet; desktop: a centred 720 px dialog.
 */
export function openCategoryDrawer(category: Json, quickFilters: string[] = DEFAULT_QUICK) {
  return openSheet<void>((close) => <CategoryDrawer root={category} quickFilters={quickFilters} close={() => close()} />, { wide: true });
}

function CategoryDrawer({ root, quickFilters, close }: { root: Json; quickFilters: string[]; close: () => void }) {
  const t = useT();
  const [path, setPath] = useState<Json[]>([root]);
  const [dir, setDir] = useState<'fwd' | 'back'>('fwd');
  useCloseOnNavigate(close);
  const here = path[path.length - 1]!;
  const name = str(here, 'name');
  const icon = [...path].reverse().map((c) => strN(c, 'icon')).find(Boolean) ?? null;
  const kids = list(here, 'children');
  const up = () => {
    if (path.length < 2) return;
    setDir('back');
    setPath((p) => p.slice(0, -1));
  };
  const down = (c: Json) => {
    setDir('fwd');
    setPath((p) => [...p, c]);
  };
  return (
    <div
      role="group"
      aria-label={name}
      onKeyDown={(e) => {
        // Backspace / Alt+← go up a level first, as Android back does in the app.
        if (path.length > 1 && (e.key === 'Backspace' || (e.altKey && e.key === 'ArrowLeft'))) {
          e.preventDefault();
          up();
        }
      }}
    >
      <div className="flex items-center gap-1 px-2 pb-1 md:px-4">
        <span className={cn('overflow-hidden transition-[width] duration-[240ms] ease-[var(--sw-ease-atelier)]', path.length > 1 ? 'w-11' : 'w-3')}>
          {path.length > 1 && (
            <button type="button" onClick={up} aria-label={t('common.back')} className="flex size-11 items-center justify-center rounded-full hover:bg-[color-mix(in_srgb,var(--sw-ink)_6%,transparent)]">
              <Icon icon={Ic.chevronLeft} size={22} />
            </button>
          )}
        </span>
        <h2 key={name} className="t-display-s min-w-0 flex-1 truncate text-ink" style={{ animation: 'sw-fade-in 240ms both' }}>
          {name}
        </h2>
        <button type="button" onClick={close} aria-label={t('common.close')} className="flex size-11 items-center justify-center rounded-full hover:bg-[color-mix(in_srgb,var(--sw-ink)_6%,transparent)]">
          <Icon icon={Ic.x} size={22} />
        </button>
      </div>
      <div key={str(here, 'id')} className={dir === 'fwd' ? 'sw-level-fwd' : 'sw-level-back'}>
        {quickFilters.some((k) => QUICK[k]) && (
          <div className="scrollbar-none flex gap-2 overflow-x-auto px-5 py-3 md:px-6">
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
        <ul className="grid grid-cols-3 gap-x-3 gap-y-4 px-5 pb-2 pt-1 md:grid-cols-4 md:px-6">
          {kids.map((c, i) => (
            <li key={str(c, 'id')} style={{ animation: `sw-reveal 360ms var(--sw-ease-atelier) ${Math.min(i, 9) * 20}ms both`, ['--rise' as string]: '8px' }}>
              <Tile category={c} icon={strN(c, 'icon') ?? icon} onDown={down} />
            </li>
          ))}
        </ul>
      </div>
      <div className="px-5 pb-5 pt-3 md:px-6">
        <NavLink
          href={categoryHref(str(here, 'slug'), name)}
          className="press flex h-[52px] w-full items-center justify-center gap-2 rounded-sm bg-ink text-on-ink transition-opacity hover:opacity-90"
        >
          <span className="t-title-m">{t('category.viewAll', { name })}</span>
          <LinkPendingIcon icon={<Icon icon={Ic.arrowRight} size={18} />} size="xs" />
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
          <SwImage media={obj(category, 'image')} aspect={1} rounded="rounded-md" sizes="(min-width:768px) 160px, 30vw" />
        ) : (
          <span className="flex aspect-square items-center justify-center rounded-md bg-blush text-ink">
            <Icon icon={categoryIcon(icon)} size={26} />
          </span>
        )}
        {more && (
          <span className="absolute bottom-1.5 right-1.5 flex size-5 items-center justify-center rounded-full text-ink" style={{ background: 'color-mix(in srgb, var(--sw-surface) 92%, transparent)' }}>
            <Icon icon={Ic.chevronRight} size={12} />
          </span>
        )}
      </span>
      <span className="t-caption mt-2 block truncate text-center font-semibold text-ink">{str(category, 'name')}</span>
    </>
  );
}

/** Drawer tile: 1:1 photo (or the icon on blush) and the name; › when there is a level below. */
function Tile({ category, icon, onDown }: { category: Json; icon: string | null; onDown: (c: Json) => void }) {
  const t = useT();
  if (flag(category, 'hasChildren'))
    return (
      <button type="button" onClick={() => onDown(category)} aria-label={t('category.subcategories', { name: str(category, 'name') })} className="press block w-full">
        <TileFace category={category} icon={icon} />
      </button>
    );
  return (
    <PLink href={categoryHref(str(category, 'slug'), str(category, 'name'))} label={str(category, 'name')} className="block">
      <TileFace category={category} icon={icon} />
    </PLink>
  );
}

/* ------------------------------------------------------------------ all categories */

/** The whole tree: roots as section headers ("View all" on the right), children as rows (› opens the drawer). */
export function openAllCategories(roots: Json[], quickFilters: string[] = DEFAULT_QUICK, title = 'All categories') {
  return openSheet<void>((close) => <AllCategories roots={roots} quickFilters={quickFilters} close={() => close()} />, { title, expand: true });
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
            <div className="flex items-center px-5 pb-1 pt-5">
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
      <button type="button" className={cls} aria-label={`${str(c, 'name')}, ${t('menu.hasSubcategories')}`} onClick={() => void openCategoryDrawer(c, quickFilters)}>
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
