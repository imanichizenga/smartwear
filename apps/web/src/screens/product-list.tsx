'use client';

import { useMemo, useState } from 'react';
import { list, type Json } from '@/lib/json';
import { ChoiceChip } from '@/components/ui/kit';
import { useSearchParams } from 'next/navigation';
import { ProductGridView } from '@/components/product/product-grid-view';
import { AppBar } from '@/components/shell/app-shell';
import { useCategories, useT } from '@/lib/hooks';
import { useBack } from '@/lib/nav';

/** Category, collection or brand listing: serif title, 4:5 grid with infinite scroll. */
export function ProductListScreen({ category, collection, brand: brandProp, title: serverTitle, intro, initial }: { category?: string; collection?: string; brand?: string; title?: string | null; intro?: string | null; initial?: Json | null }) {
  const t = useT();
  const sp = useSearchParams();
  const back = useBack('/');
  const title = serverTitle || sp.get('title') || t('home.newIn');
  const brand = brandProp ?? sp.get('brand');
  const [total, setTotal] = useState<number | null>(null);
  // Quick filters from the category drawer / header menu (same route params as the app): sort, isNew, onSale, badge.
  const sort = sp.get('sort');
  const filters = useMemo(() => Object.fromEntries((['isNew', 'onSale', 'badge'] as const).flatMap((k) => (sp.get(k) ? [[k, [sp.get(k)!]]] : []))), [sp]);
  const filtered = !!sort || Object.keys(filters).length > 0;
  // A category with subcategories gets a chips row ("All" first); a chip swaps the grid in place.
  const subs = useSubcategories(category && category !== 'all' ? category : null);
  const [sub, setSub] = useState<string | null>(null);
  return (
    <main className="min-h-dvh pb-16">
      <div className="sw-container">
        <AppBar
          title={
            <span className="flex items-baseline gap-3">
              <h1 className="truncate md:t-display-l">{title}</h1>
              {total != null && <span className="t-caption hidden shrink-0 text-muted md:inline">{t('search.results', { count: total })}</span>}
            </span>
          }
          onBack={back}
        />
        {intro && <p className="t-body-m max-w-2xl px-5 pb-2 text-muted md:px-0 md:pt-2">{intro}</p>}
        {subs.length > 0 && (
          <div className="scrollbar-none -mx-5 flex gap-2 overflow-x-auto px-5 py-2 md:mx-0 md:px-0 md:pt-4" role="group" aria-label={t('category.subcategories', { name: title })}>
            <ChoiceChip label={t('home.categories.all')} selected={sub == null} onPress={() => setSub(null)} />
            {subs.map((c) => (
              <ChoiceChip key={String(c.id)} label={String(c.name)} selected={sub === c.slug} onPress={() => setSub(String(c.slug))} />
            ))}
          </div>
        )}
        <ProductGridView
          query={{ category: sub ?? (category === 'all' ? null : category), collection, brand, sort, filters }}
          onTotal={setTotal}
          className="md:pt-4"
          initial={filtered || sub ? undefined : initial}
        />
      </div>
    </main>
  );
}

/** A category's subcategories from the cached nav tree: empty ones hidden, single-child pass-through levels skipped. */
function useSubcategories(slug: string | null): Json[] {
  const cats = useCategories().data;
  return useMemo(() => {
    if (!slug || !cats) return [];
    const find = (xs: Json[]): Json | null => {
      for (const x of xs) {
        if (x.slug === slug) return x;
        const hit = find(list(x, 'children'));
        if (hit) return hit;
      }
      return null;
    };
    const live = (n: Json) => list(n, 'children').filter((c) => typeof c.productCount !== 'number' || (c.productCount as number) > 0);
    const node = find(cats);
    if (!node) return [];
    let kids = live(node);
    while (kids.length === 1 && live(kids[0]!).length) kids = live(kids[0]!);
    return kids;
  }, [slug, cats]);
}
