'use client';

import { categoryIcon, Ic, Icon } from '@/components/ui/icons';
import { cn } from '@/components/ui/cn';
import { LinkPendingIcon, NavLink } from '@/components/ui/nav-link';
import { SwImage } from '@/components/ui/sw-image';
import { useT } from '@/lib/hooks';
import { flag, list, obj, str, strN, type Json } from '@/lib/json';
import { categoryHref, DEFAULT_QUICK, openCategoryDrawer } from './category-drawer';

/**
 * Home's inline category row, shown only when an admin picks `chips` or `circles` (the default `menu` puts the
 * categories in the header). Parents open the drawer; leaves open their list with our loader in place.
 */
export function CategoryBarRow({ section }: { section: Json }) {
  const t = useT();
  const items = list(section, 'items');
  if (!items.length) return null;
  const circles = str(section, 'style') === 'circles';
  const quick = Array.isArray(section.quickFilters) ? (section.quickFilters as string[]) : DEFAULT_QUICK;
  const showAll = section.showAll !== false && !circles;
  const chip = 'press inline-flex h-9 shrink-0 items-center gap-1.5 rounded-full border px-3.5 t-title-s';
  return (
    <nav aria-label={t('home.categories')} className="-mx-5 md:mx-0">
      {circles && flag(section, 'showLabel') && <p className="t-label-s px-5 pt-3 text-muted md:px-0">{t('home.categories')}</p>}
      <div className="scrollbar-none flex gap-2 overflow-x-auto px-5 py-2 md:px-0" style={{ maskImage: 'linear-gradient(to right, #000 calc(100% - 16px), transparent)' }}>
        {showAll && (
          <button type="button" className={cn(chip, 'border-ink bg-ink text-on-ink')} onClick={() => window.scrollTo({ top: 0, behavior: 'smooth' })} style={{ fontWeight: 500 }}>
            {t('home.categories.all')}
          </button>
        )}
        {items.map((c) => {
          const name = str(c, 'name');
          const more = flag(c, 'hasChildren');
          const image = obj(c, 'image');
          if (circles) {
            const face = (
              <>
                <span className="relative block size-[52px]">
                  <span className="block size-[52px] overflow-hidden rounded-full">
                    {image ? <SwImage media={image} aspect={1} rounded="" sizes="52px" /> : <span className="flex size-full items-center justify-center bg-blush text-ink"><Icon icon={categoryIcon(strN(c, 'icon'))} size={22} /></span>}
                  </span>
                  {more && <span className="absolute -bottom-0.5 -right-0.5 flex size-[18px] items-center justify-center rounded-full border border-hairline bg-surface text-muted"><Icon icon={Ic.chevronDown} size={10} /></span>}
                </span>
                <span className="t-caption mt-1.5 block w-16 truncate text-center text-ink">{name}</span>
              </>
            );
            return more ? (
              <button key={str(c, 'id')} type="button" className="press flex shrink-0 flex-col items-center" aria-label={t('category.subcategories', { name })} onClick={() => void openCategoryDrawer(c, quick)}>{face}</button>
            ) : (
              <NavLink key={str(c, 'id')} href={categoryHref(str(c, 'slug'), name)} className="press flex shrink-0 flex-col items-center">{face}</NavLink>
            );
          }
          return more ? (
            <button key={str(c, 'id')} type="button" className={cn(chip, 'border-hairline bg-surface text-ink')} style={{ fontWeight: 500 }} aria-label={t('category.subcategories', { name })} onClick={() => void openCategoryDrawer(c, quick)}>
              {name}
              <Icon icon={Ic.chevronDown} size={14} className="text-muted" />
            </button>
          ) : (
            <NavLink key={str(c, 'id')} href={categoryHref(str(c, 'slug'), name)} className={cn(chip, 'border-hairline bg-surface text-ink')} style={{ fontWeight: 500 }}>
              {name}
              <LinkPendingIcon icon={<span className="block size-0" />} size="xs" />
            </NavLink>
          );
        })}
      </div>
    </nav>
  );
}
