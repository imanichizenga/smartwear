'use client';

import { useCallback, useEffect, useMemo, useRef, useState, useSyncExternalStore, type KeyboardEvent, type ReactNode } from 'react';
import { usePathname, useSearchParams } from 'next/navigation';
import { keepPreviousData, useInfiniteQuery, useQuery } from '@tanstack/react-query';
import { categoryHref } from '@/components/home/category-drawer';
import { gridCols, ProductCard, WishButton } from '@/components/product/product-card';
import { ALoader } from '@/components/ui/aloader';
import { SwButton, SwIconButton } from '@/components/ui/button';
import { cn } from '@/components/ui/cn';
import { Ic, Icon } from '@/components/ui/icons';
import { ChoiceChip, EmptyState, hexColor, LoadError, PriceTag, RatingStars, Reveal, SearchBar, Skeleton, SkeletonLine, SwatchDots, SwChip, Switch, toneOf } from '@/components/ui/kit';
import { NavLink } from '@/components/ui/nav-link';
import { openSheet } from '@/components/ui/overlay';
import { PLink } from '@/components/ui/plink';
import { SwImage } from '@/components/ui/sw-image';
import { api } from '@/lib/api';
import { prefetchProduct, useT, useWishlist } from '@/lib/hooks';
import { int, intN, list, num, obj, str, strN, type Json } from '@/lib/json';
import { formatMoney } from '@/lib/money';
import { useAppNav } from '@/lib/nav';
import { usePrefs, useSession } from '@/lib/session';

type T = ReturnType<typeof useT>;
const strings = (v: unknown): string[] => (Array.isArray(v) ? v.filter((x): x is string => typeof x === 'string' && x.trim() !== '') : []);
const SORTS = ['relevance', 'newest', 'price_asc', 'price_desc', 'popular'];

/* ================================================================ recent searches */

/**
 * Recent searches: saved only when a search is *run* (Enter, a completion, a recent/trending tap) or a product is
 * opened from it — never per keystroke. Normalised, newest first, 10 kept. Signed-in shoppers sync them to their
 * account (merged on sign-in), the same list the app keeps.
 */
const RECENT = 'sw.recentSearches';
const KEEP = 10;
const norm = (q: string) => q.trim().replace(/\s+/g, ' ');
const dedupe = (xs: string[], n: number) => {
  const seen = new Set<string>();
  return xs.map(norm).filter((x) => x && !seen.has(x.toLowerCase()) && seen.add(x.toLowerCase())).slice(0, n);
};

let recent: string[] | null = null;
const listeners = new Set<() => void>();
let pushTimer: ReturnType<typeof setTimeout> | undefined;
let signedIn = false;
const EMPTY: string[] = [];

function readRecent(): string[] {
  if (recent) return recent;
  try {
    recent = strings(JSON.parse(localStorage.getItem(RECENT) || '[]'));
  } catch {
    recent = [];
  }
  return recent;
}
function setRecent(next: string[], sync = true) {
  recent = next;
  try {
    localStorage.setItem(RECENT, JSON.stringify(next));
  } catch {
    /* private mode */
  }
  listeners.forEach((l) => l());
  if (!sync || !signedIn) return;
  clearTimeout(pushTimer);
  pushTimer = setTimeout(() => void api.put('/me/recent-searches', { items: recent }).catch(() => {}), 800);
}
const recentStore = {
  add: (q: string) => norm(q) && setRecent(dedupe([q, ...readRecent()], KEEP)),
  remove: (q: string) => setRecent(readRecent().filter((x) => x.toLowerCase() !== q.toLowerCase())),
  clear: () => setRecent([]),
  async merge() {
    try {
      const server = strings((await api.get<Json>('/me/recent-searches')).items);
      const merged = dedupe([...readRecent(), ...server], 20);
      setRecent(merged.slice(0, KEEP), false);
      await api.put('/me/recent-searches', { items: merged });
    } catch {
      // Offline: local history still works and syncs next time.
    }
  },
};

function useRecent() {
  const session = useSession();
  useEffect(() => {
    const was = signedIn;
    signedIn = session.signedIn;
    if (session.signedIn && !was) void recentStore.merge();
  }, [session.signedIn]);
  return useSyncExternalStore(
    (l) => (listeners.add(l), () => listeners.delete(l)),
    readRecent,
    () => EMPTY,
  );
}

const report = (type: 'submit' | 'click', q: string, results?: number) => void api.post('/search/events', { type, q, ...(results != null ? { results } : {}) }).catch(() => {});

/* ================================================================ results query */

interface Args {
  q: string;
  sort: string | null;
  filters: Record<string, string[]>;
  noParse: string[];
  noCorrect: boolean;
}
const fresh = (q: string, sort: string | null = null): Args => ({ q, sort, filters: {}, noParse: [], noCorrect: false });

function useSearchResults(args: Args | null) {
  return useInfiniteQuery({
    queryKey: ['search', args],
    enabled: !!args,
    placeholderData: keepPreviousData, // the filter bar stays steady while a refined search loads
    initialPageParam: null as string | null,
    queryFn: ({ pageParam }) =>
      api.get<Json>('/products', {
        q: args!.q,
        sort: args!.sort,
        cursor: pageParam,
        limit: 20,
        view: 'search',
        event: 'refine', // the submit itself is reported once, by the screen
        facets: pageParam ? null : '1',
        noParse: args!.noParse.length ? [...args!.noParse].sort().join(',') : null,
        noCorrect: args!.noCorrect ? '1' : null,
        ...Object.fromEntries(Object.entries(args!.filters).map(([k, v]) => [k, v.join(',')])),
      }),
    getNextPageParam: (last) => (typeof last.nextCursor === 'string' ? last.nextCursor : null),
  });
}

/* ================================================================ screen */

type Phase = 'idle' | 'typing' | 'results';

/**
 * Search is only about searching: recent + trending when empty, live suggestions while typing, detailed results
 * after submit (Postgres FTS + stemming + synonyms + trigram typo tolerance on the API). The submitted words live in
 * the URL (`?q=`), so Back from results returns to editing them, and a shared link opens the results.
 */
export function SearchScreen() {
  const t = useT();
  const pathname = usePathname();
  const sp = useSearchParams();
  // The submitted words, from the URL. Back/forward over our own history entries is read from popstate directly:
  // useSearchParams does not always see a natively pushed entry being popped.
  const [urlQ, setUrlQ] = useState(() => norm(sp.get('q') ?? ''));
  useEffect(() => {
    const sync = () => setUrlQ(norm(new URLSearchParams(window.location.search).get('q') ?? ''));
    window.addEventListener('popstate', sync);
    return () => window.removeEventListener('popstate', sync);
  }, []);
  const [text, setText] = useState(urlQ);
  const [phase, setPhase] = useState<Phase>(urlQ ? 'results' : 'idle');
  const [args, setArgs] = useState<Args | null>(urlQ ? fresh(urlQ, sp.get('sort')) : null);
  const [suggest, setSuggest] = useState<{ q: string; data: Json } | null>(null);
  const [busy, setBusy] = useState(false);
  const [view, setView] = useState<'list' | 'grid'>('list');
  const input = useRef<HTMLInputElement>(null);
  const seq = useRef(0);
  const debounce = useRef<ReturnType<typeof setTimeout>>(undefined);
  const busyTimer = useRef<ReturnType<typeof setTimeout>>(undefined);
  const toReport = useRef<string | null>(null);

  useEffect(() => {
    if (localStorage.getItem('sw.searchView') === 'grid') setView('grid');
    if (!urlQ) input.current?.focus();
    return () => {
      clearTimeout(debounce.current);
      clearTimeout(busyTimer.current);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  /** As-you-type suggestions; answers for older text are dropped; our loader shows only past 150 ms. */
  const fetchSuggest = useCallback(async (q: string) => {
    const id = ++seq.current;
    clearTimeout(busyTimer.current);
    busyTimer.current = setTimeout(() => id === seq.current && setBusy(true), 150);
    try {
      const data = await api.get<Json>('/search/suggest', { q });
      if (id === seq.current) setSuggest({ q, data });
    } catch {
      // Suggestions are a nicety; the shopper can still submit.
    } finally {
      if (id === seq.current) {
        clearTimeout(busyTimer.current);
        setBusy(false);
      }
    }
  }, []);

  const onChange = (v: string) => {
    setText(v);
    clearTimeout(debounce.current);
    const q = v.trim();
    if (!q) {
      seq.current++;
      clearTimeout(busyTimer.current);
      setBusy(false);
      setPhase('idle');
      return;
    }
    setPhase('typing');
    debounce.current = setTimeout(() => void fetchSuggest(q), 180);
  };

  const writeUrl = (q: string | null, sort: string | null, push: boolean) => {
    const p = new URLSearchParams();
    if (q) p.set('q', q);
    if (q && sort) p.set('sort', sort);
    const next = p.toString() ? `${pathname}?${p}` : pathname;
    if (window.location.pathname !== pathname || `${window.location.pathname}${window.location.search}` === next) return setUrlQ(q ?? '');
    // Native history calls are synced into useSearchParams by Next without a server round trip.
    if (push) window.history.pushState(window.history.state, '', next);
    else window.history.replaceState(window.history.state, '', next);
    setUrlQ(q ?? '');
  };

  const submit = (raw: string) => {
    const q = norm(raw);
    if (!q) return;
    clearTimeout(debounce.current);
    clearTimeout(busyTimer.current);
    seq.current++;
    setBusy(false);
    setText(q);
    recentStore.add(q);
    setArgs(fresh(q));
    setPhase('results');
    input.current?.blur();
    // One submit event per search the shopper ran (re-sorting or filtering is not another search): sent when its
    // first page lands, with the result count.
    toReport.current = q;
    writeUrl(q, null, phase !== 'results' || !urlQ);
  };

  // Back / forward: `?q=` present → its results; gone → back to editing the same words.
  useEffect(() => {
    if (urlQ && urlQ !== args?.q) {
      setText(urlQ);
      setArgs(fresh(urlQ, sp.get('sort')));
      setPhase('results');
    } else if (!urlQ && phase === 'results') {
      setPhase(text.trim() ? 'typing' : 'idle');
      if (text.trim()) void fetchSuggest(text.trim());
      input.current?.focus();
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [urlQ]);

  const refine = (a: Args) => {
    setArgs(a);
    writeUrl(a.q, a.sort, false);
  };

  const fill = (q: string) => {
    onChange(`${q} `);
    input.current?.focus();
  };

  const clear = () => {
    onChange('');
    setArgs(null);
    writeUrl(null, null, false);
    input.current?.focus();
  };

  const setListView = (v: 'list' | 'grid') => {
    setView(v);
    try {
      localStorage.setItem('sw.searchView', v);
    } catch {
      /* ignore */
    }
  };

  // ↓ from the field walks into the suggestions; ↑/↓ move between them; Escape returns to the field.
  const list_ = useRef<HTMLDivElement>(null);
  const rows = () => [...(list_.current?.querySelectorAll<HTMLElement>('[data-sugg], [data-sugg-wrap] > a') ?? [])];
  const onFieldKey = (e: KeyboardEvent<HTMLInputElement>) => {
    if (e.key === 'Enter') {
      e.preventDefault();
      submit(text);
    } else if (e.key === 'ArrowDown' && phase === 'typing') {
      e.preventDefault();
      rows()[0]?.focus();
    } else if (e.key === 'Escape' && text) {
      e.preventDefault();
      clear();
    }
  };
  const onListKey = (e: KeyboardEvent<HTMLDivElement>) => {
    const r = rows();
    const i = r.indexOf(document.activeElement as HTMLElement);
    if (i < 0) return;
    if (e.key === 'ArrowDown') {
      e.preventDefault();
      r[Math.min(i + 1, r.length - 1)]?.focus();
    } else if (e.key === 'ArrowUp') {
      e.preventDefault();
      (i === 0 ? input.current : r[i - 1])?.focus();
    } else if (e.key === 'Escape') {
      e.preventDefault();
      input.current?.focus();
    }
  };

  const typed = text.trim();
  return (
    <main className="pb-tabbar min-h-dvh">
      <div className="sticky top-0 z-30 bg-[color-mix(in_srgb,var(--sw-canvas)_94%,transparent)] pt-[env(safe-area-inset-top)] backdrop-blur-md md:top-16">
        <div className="sw-container">
          <div className="px-5 pb-2 pt-3 md:px-0 md:pt-6">
            <SearchBar
              ref={input}
              value={text}
              busy={busy}
              onChange={(e) => onChange(e.target.value)}
              onKeyDown={onFieldKey}
              onFocus={() => {
                if (phase === 'results' && typed) {
                  setPhase('typing');
                  void fetchSuggest(typed);
                }
              }}
              placeholder={t('search.placeholder')}
              aria-label={t('common.search')}
              aria-controls="search-suggestions"
              aria-expanded={phase === 'typing'}
              role="combobox"
              autoComplete="off"
              className="md:h-14"
              trailing={text ? <SwIconButton icon={Ic.x} size={40} label={t('search.clear')} onPress={clear} /> : null}
            />
          </div>
          {phase === 'results' && args && <ResultsBar args={args} view={view} onView={setListView} onArgs={refine} t={t} />}
        </div>
      </div>
      <div className="sw-container">
        {phase === 'idle' && (
          <div key="idle" className="sw-fade-in">
            <Idle onSearch={submit} />
          </div>
        )}
        {phase === 'typing' && (
          <div key="typing" id="search-suggestions" ref={list_} onKeyDown={onListKey} className="sw-fade-in md:max-w-2xl">
            <Typing typed={typed} data={suggest?.data ?? null} onSubmit={submit} onFill={fill} />
          </div>
        )}
        {phase === 'results' && args && (
          <div key="results" className="sw-fade-in">
            <Results
              args={args}
              view={view}
              onArgs={refine}
              onSearch={submit}
              related={suggest?.q === args.q ? suggest.data : null}
              onLoaded={(n) => {
                if (toReport.current !== args.q) return;
                toReport.current = null;
                report('submit', args.q, n);
              }}
            />
          </div>
        )}
      </div>
    </main>
  );
}

/* ================================================================ idle */

function SectionLabel({ children, action }: { children: ReactNode; action?: ReactNode }) {
  return (
    <div className="flex items-center px-5 pb-2 pt-6 md:px-0">
      <h2 className="t-label flex-1 text-muted">{children}</h2>
      {action}
    </div>
  );
}

const useTrending = () => strings(useQuery({ queryKey: ['suggest', ''], queryFn: () => api.get<Json>('/search/suggest', { q: '' }), staleTime: 5 * 60_000 }).data?.trending);

function Idle({ onSearch }: { onSearch: (q: string) => void }) {
  const t = useT();
  const items = useRecent();
  const trending = useTrending();
  if (!items.length && !trending.length) return <EmptyState title={t('search.idle.title')} body={t('search.idle.body')} icon={Ic.search} className="pt-16" />;
  return (
    <div className="pb-8 md:grid md:grid-cols-2 md:gap-12">
      {items.length > 0 && (
        <section>
          <SectionLabel
            action={
              <button type="button" onClick={recentStore.clear} className="t-caption py-2 underline">
                {t('search.clearAll')}
              </button>
            }
          >
            {t('search.recent')}
          </SectionLabel>
          <ul>
            {items.map((r) => (
              <RecentRow key={r.toLowerCase()} q={r} onSearch={onSearch} />
            ))}
          </ul>
        </section>
      )}
      {trending.length > 0 && (
        <section>
          <SectionLabel>{t('search.trending')}</SectionLabel>
          <div className="flex flex-wrap gap-2 px-5 md:px-0">
            {trending.map((x) => (
              <ChoiceChip key={x} label={x} selected={false} leading={<Icon icon={Ic.flame} size={14} className="text-accent" />} onPress={() => onSearch(x)} />
            ))}
          </div>
        </section>
      )}
    </div>
  );
}

/** 48 px recent row; removing it folds the row away before the list drops it. */
function RecentRow({ q, onSearch }: { q: string; onSearch: (q: string) => void }) {
  const t = useT();
  const [out, setOut] = useState(false);
  return (
    <li
      className="grid transition-[grid-template-rows,opacity] duration-[240ms] ease-[var(--sw-ease-atelier)] motion-reduce:transition-none"
      style={{ gridTemplateRows: out ? '0fr' : '1fr', opacity: out ? 0 : 1 }}
      onTransitionEnd={(e) => out && e.propertyName === 'grid-template-rows' && recentStore.remove(q)}
    >
      <div className="flex min-h-12 items-center overflow-hidden pl-5 pr-2 md:px-0">
        <button type="button" onClick={() => onSearch(q)} className="flex min-h-12 min-w-0 flex-1 items-center gap-3 text-left hover:underline">
          <Icon icon={Ic.history} size={16} className="shrink-0 text-muted" />
          <span className="t-body-m truncate text-ink">{q}</span>
        </button>
        <SwIconButton
          icon={Ic.x}
          size={40}
          iconSize={18}
          color="var(--sw-muted)"
          label={t('search.removeRecent', { q })}
          onPress={() => (window.matchMedia('(prefers-reduced-motion: reduce)').matches ? recentStore.remove(q) : setOut(true))}
        />
      </div>
    </li>
  );
}

/* ================================================================ typing */

const rowCls = 'flex w-full items-center text-left outline-none transition-colors hover:bg-[color-mix(in_srgb,var(--sw-ink)_4%,transparent)] focus-visible:bg-[color-mix(in_srgb,var(--sw-ink)_6%,transparent)] md:rounded-sm';

function Typing({ typed, data, onSubmit, onFill }: { typed: string; data: Json | null; onSubmit: (q: string) => void; onFill: (q: string) => void }) {
  const t = useT();
  const completions = strings(data?.completions ?? data?.queries).filter((c) => c.toLowerCase() !== typed.toLowerCase()).slice(0, 6);
  const cats = list(data, 'categories').slice(0, 4);
  const brands = list(data, 'brands').slice(0, 3);
  const products = list(data, 'products').slice(0, 4);
  return (
    <div className="pb-8" role="listbox" aria-label={t('search.section.searches')}>
      {/* The typed words themselves first: Enter does the same. */}
      <Completion text={typed} typed={typed} onSubmit={onSubmit} />
      {completions.map((c) => (
        <Completion key={c} text={c} typed={typed} onSubmit={onSubmit} onFill={onFill} />
      ))}
      {cats.length > 0 && (
        <>
          <SectionLabel>{t('search.section.categories')}</SectionLabel>
          {cats.map((c) => (
            <SuggestLink key={str(c, 'id')} href={categoryHref(str(c, 'slug'), str(c, 'name'))} icon={Ic.layoutGrid} title={str(c, 'name')} subtitle={strN(c, 'context')} />
          ))}
        </>
      )}
      {brands.length > 0 && (
        <>
          <SectionLabel>{t('search.section.brands')}</SectionLabel>
          {brands.map((b) => (
            <SuggestLink key={str(b, 'id')} href={categoryHref('all', str(b, 'name'), { brand: str(b, 'slug') })} icon={Ic.tag} title={str(b, 'name')} />
          ))}
        </>
      )}
      {products.length > 0 && (
        <>
          <SectionLabel>{t('search.section.products')}</SectionLabel>
          {products.map((p) => (
            <ProductSuggestion key={str(p, 'id')} product={p} q={typed} />
          ))}
        </>
      )}
    </div>
  );
}

/** A completion: the typed part in regular weight, the rest in bold; ↖ puts it in the field without searching. */
function Completion({ text, typed, onSubmit, onFill }: { text: string; typed: string; onSubmit: (q: string) => void; onFill?: (q: string) => void }) {
  const t = useT();
  const starts = !!typed && text.toLowerCase().startsWith(typed.toLowerCase());
  return (
    <div className="sw-fade-in flex min-h-12 items-center pr-2">
      <button type="button" data-sugg role="option" aria-selected={false} aria-label={text} onClick={() => onSubmit(text)} className={cn(rowCls, 'min-h-12 flex-1 gap-3 pl-5 md:pl-3')}>
        <Icon icon={Ic.search} size={16} className="shrink-0 text-muted" />
        <span className="t-body-m min-w-0 flex-1 truncate text-ink">
          {starts && text.slice(0, typed.length)}
          <b className="font-bold">{starts ? text.slice(typed.length) : text}</b>
        </span>
      </button>
      {onFill ? (
        <button type="button" aria-label={t('search.fill', { q: text })} onClick={() => onFill(text)} className="flex size-10 shrink-0 items-center justify-center rounded-full text-muted hover:bg-[color-mix(in_srgb,var(--sw-ink)_6%,transparent)]">
          <Icon icon={Ic.arrowLeft} size={18} className="rotate-45" />
        </button>
      ) : (
        <span className="w-10 shrink-0" />
      )}
    </div>
  );
}

function SuggestLink({ href, icon, title, subtitle }: { href: string; icon: typeof Ic.tag; title: string; subtitle?: string | null }) {
  return (
    <NavLink href={href} data-sugg aria-label={subtitle ? `${title}, ${subtitle}` : title} className={cn(rowCls, 'sw-fade-in min-h-[52px] gap-3 px-5 py-1.5 md:px-3')}>
      <span className="flex size-8 shrink-0 items-center justify-center rounded-full bg-blush text-ink">
        <Icon icon={icon} size={15} />
      </span>
      <span className="min-w-0 flex-1">
        <span className="t-body-m block truncate text-ink">{title}</span>
        {subtitle && <span className="t-caption block truncate text-muted">{subtitle}</span>}
      </span>
      <Icon icon={Ic.chevronRight} size={16} className="text-subtle" />
    </NavLink>
  );
}

/** Compact product suggestion: 48×60 photo, brand, title, price. */
function ProductSuggestion({ product: p, q }: { product: Json; q: string }) {
  const nav = useAppNav();
  const slug = str(p, 'slug');
  return (
    <div data-sugg-wrap className="sw-fade-in">
    <PLink
      href={`/p/${encodeURIComponent(slug)}`}
      label={str(p, 'title')}
      onNavigate={() => {
        recentStore.add(q);
        report('click', q);
        return nav.openProduct(p);
      }}
      scale={false}
    >
      <span className={cn(rowCls, 'gap-3 px-5 py-2 md:px-3')} onPointerDown={() => void prefetchProduct(slug)}>
        <span className="w-12 shrink-0">
          <SwImage media={obj(p, 'cover')} aspect={4 / 5} rounded="rounded-sm" sizes="48px" alt="" />
        </span>
        <span className="min-w-0 flex-1">
          <span className="t-label-s block truncate text-muted">{str(obj(p, 'brand'), 'name')}</span>
          <span className="t-body-s mt-0.5 block truncate text-ink">{str(p, 'title')}</span>
          <span className="mt-0.5 block">
            <PriceTag price={obj(p, 'price')} range={obj(p, 'priceRange')} size="s" showBulk={false} />
          </span>
        </span>
      </span>
    </PLink>
    </div>
  );
}

/* ================================================================ results */

function Results({ args, view, onArgs, onSearch, related, onLoaded }: { args: Args; view: 'list' | 'grid'; onArgs: (a: Args) => void; onSearch: (q: string) => void; related: Json | null; onLoaded: (results: number) => void }) {
  const t = useT();
  const q = useSearchResults(args);
  const pages = useMemo(() => q.data?.pages ?? [], [q.data]);
  const items = useMemo(() => pages.flatMap((p) => list(p, 'items')), [pages]);
  const first = pages[0];
  const sentinel = useRef<HTMLDivElement>(null);

  useEffect(() => {
    const el = sentinel.current;
    if (!el) return;
    const io = new IntersectionObserver((es) => es.some((e) => e.isIntersecting) && q.hasNextPage && !q.isFetchingNextPage && !q.isFetchNextPageError && void q.fetchNextPage(), { rootMargin: '600px 0px' });
    io.observe(el);
    return () => io.disconnect();
  }, [q.hasNextPage, q.isFetchingNextPage, q.isFetchNextPageError, q]);

  const loaded = !q.isPending && !q.isPlaceholderData && !q.isError;
  const total = typeof first?.total === 'number' ? int(first, 'total') : items.length;
  useEffect(() => {
    if (loaded) onLoaded(total);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [loaded, args.q]);

  if (q.isPending || q.isPlaceholderData) return <ResultsSkeleton view={view} />;
  if (q.isError && !items.length) return <div className="flex min-h-[50vh] items-center justify-center"><LoadError error={q.error} onRetry={() => void q.refetch()} /></div>;
  if (!items.length) return <NoResults q={args.q} related={related} onSearch={onSearch} />;

  const count = total;
  const corrected = obj(first, 'corrected');
  const firstPage = list(first, 'items').length;
  return (
    <div>
      <div className="px-5 pb-2 pt-1 md:px-0">
        <p className="t-caption text-muted" aria-live="polite">{t('search.resultsFor', { count, q: strN(corrected, 'to') ?? args.q })}</p>
        {corrected && (
          <>
            <p className="t-body-s mt-1 text-ink">
              {t('search.showingFor')} <b className="font-bold">{str(corrected, 'to')}</b>
            </p>
            <button type="button" onClick={() => onArgs({ ...args, noCorrect: true })} className="t-caption py-1 text-ink underline decoration-[var(--sw-accent)]">
              {t('search.insteadFor', { q: args.q })}
            </button>
          </>
        )}
      </div>
      {view === 'list' ? (
        <ul className="md:grid md:grid-cols-2 md:gap-x-8 xl:grid-cols-3">
          {items.map((p, i) => (
            <li key={str(p, 'id')} className="border-hairline [&:not(:first-child)]:border-t md:border-t-0 md:[&]:border-b">
              {i < firstPage ? (
                <Reveal index={Math.min(i, 6)} offset={10}>
                  <ResultRow product={p} q={args.q} />
                </Reveal>
              ) : (
                <ResultRow product={p} q={args.q} />
              )}
            </li>
          ))}
        </ul>
      ) : (
        <div className={cn(gridCols, 'px-5 pt-2 md:px-0')}>
          {items.map((p, i) => (
            <div key={str(p, 'id')} onClickCapture={() => (recentStore.add(args.q), report('click', args.q))}>
              {i < firstPage ? (
                <Reveal index={i < 6 ? i : i % 2}>
                  <ProductCard product={p} priority={i < 4} />
                </Reveal>
              ) : (
                <ProductCard product={p} />
              )}
            </div>
          ))}
        </div>
      )}
      <div ref={sentinel} className="flex justify-center pb-8 pt-6">
        {q.isFetchingNextPage ? <ALoader size="sm" label={t('common.loading')} /> : q.isFetchNextPageError ? <SwButton label={t('common.retry')} icon={Ic.refreshCw} variant="ghost" onPress={() => q.fetchNextPage()} /> : null}
      </div>
    </div>
  );
}

/** Title with the API's matched ranges (`highlight: [[start, end], …]`) in bold. */
function Highlighted({ text, spans }: { text: string; spans: unknown }) {
  const ranges = (Array.isArray(spans) ? spans : [])
    .filter((s): s is [number, number] => Array.isArray(s) && typeof s[0] === 'number' && typeof s[1] === 'number')
    .map(([a, b]) => [Math.max(0, Math.min(a, text.length)), Math.max(0, Math.min(b, text.length))] as const)
    .sort((x, y) => x[0] - y[0]);
  const out: ReactNode[] = [];
  let at = 0;
  for (const [a, b] of ranges) {
    if (a < at || b <= a) continue;
    if (a > at) out.push(text.slice(at, a));
    out.push(<b key={a} className="font-bold">{text.slice(a, b)}</b>);
    at = b;
  }
  if (at < text.length) out.push(text.slice(at));
  return <>{out}</>;
}

/** The app's search result row: 112 px photo; brand, highlighted title, tagline, price, swatches + sizes, stock. */
function ResultRow({ product: p, q }: { product: Json; q: string }) {
  const t = useT();
  const { locale } = usePrefs();
  const nav = useAppNav();
  const wish = useWishlist().data;
  const id = str(p, 'id');
  const slug = str(p, 'slug');
  const badge = list(p, 'badges')[0];
  const inStock = p.inStock !== false;
  const low = intN(p, 'lowStock');
  const sizes = list(p, 'sizes');
  const swatches = list(p, 'swatches');
  const reviews = int(p, 'reviewCount');
  return (
    <div className="relative">
      <PLink
        href={`/p/${encodeURIComponent(slug)}`}
        label={str(p, 'title')}
        onNavigate={() => {
          recentStore.add(q);
          report('click', q);
          return nav.openProduct(p);
        }}
        className="group"
      >
        <span className="flex gap-4 px-5 py-3 md:px-0 md:py-4" onPointerDown={() => void prefetchProduct(slug)}>
          <span className={cn('w-28 shrink-0 overflow-hidden rounded-md', !inStock && 'opacity-60')}>
            <SwImage media={obj(p, 'cover')} aspect={4 / 5} rounded="rounded-md" sizes="112px" alt={str(p, 'title')} className="transition-transform duration-500 ease-[var(--sw-ease-atelier)] md:group-hover:scale-[1.03]" />
          </span>
          <span className="min-w-0 flex-1 pt-0.5">
            {badge && <SwChip label={(locale === 'sw' && str(badge, 'labelSw')) || str(badge, 'label')} tone={toneOf(str(badge, 'tone'))} className="mb-1.5" />}
            <span className="t-label-s block truncate pr-9 text-muted">{str(obj(p, 'brand'), 'name')}</span>
            <span className="t-body-m mt-1 line-clamp-2 pr-7 font-semibold text-ink">
              <Highlighted text={str(p, 'title')} spans={p.highlight} />
            </span>
            {strN(p, 'tagline') && <span className="t-caption mt-0.5 block truncate text-muted">{strN(p, 'tagline')}</span>}
            <span className="mt-2 block">
              <PriceTag price={obj(p, 'price')} range={obj(p, 'priceRange')} size="s" showBulk={false} />
            </span>
            {(swatches.length > 1 || sizes.length > 0) && (
              <span className="mt-2 flex items-center gap-2">
                {swatches.length > 1 && <SwatchDots swatches={swatches} more={int(p, 'moreSwatches')} />}
                {sizes.length > 0 && (
                  <span className="t-caption min-w-0 flex-1 truncate text-ink">
                    {sizes.map((z, i) => (
                      <span key={i}>
                        {i > 0 && <span className="text-subtle"> · </span>}
                        <span className={z.inStock === false ? 'text-subtle line-through' : undefined}>{str(z, 'label')}</span>
                      </span>
                    ))}
                  </span>
                )}
              </span>
            )}
            {((num(p, 'rating') > 0 && reviews > 0) || !inStock || low != null) && (
              <span className="mt-2 flex items-center">
                {num(p, 'rating') > 0 && reviews > 0 && <RatingStars rating={num(p, 'rating')} size={11} count={reviews} />}
                <span className="flex-1" />
                {!inStock ? <span className="t-caption text-muted">{t('product.outOfStock')}</span> : low != null && <span className="t-caption font-semibold text-warning">{t('product.lowStock', { count: low })}</span>}
              </span>
            )}
          </span>
        </span>
      </PLink>
      <span className="absolute right-2 top-1 md:right-0">
        <WishButton active={wish?.has(id) ?? false} onPress={() => void nav.toggleWishlist(id)} label={t('wishlist.add')} />
      </span>
    </div>
  );
}

function ResultsSkeleton({ view }: { view: 'list' | 'grid' }) {
  if (view === 'grid')
    return (
      <div className={cn(gridCols, 'px-5 pt-8 md:px-0')} role="status" aria-label="Loading">
        {Array.from({ length: 6 }, (_, i) => (
          <div key={i}>
            <Skeleton aspect={4 / 5} />
            <div className="mt-3 flex flex-col gap-2">
              <SkeletonLine w={60} h={10} />
              <SkeletonLine w={120} />
            </div>
          </div>
        ))}
      </div>
    );
  return (
    <div className="pt-6 md:grid md:grid-cols-2 md:gap-x-8 xl:grid-cols-3" role="status" aria-label="Loading">
      {Array.from({ length: 6 }, (_, i) => (
        <div key={i} className={cn('flex gap-4 border-hairline px-5 py-3 md:border-b md:px-0 md:py-4', i > 0 && 'border-t md:border-t-0', i >= 5 && 'hidden md:flex')}>
          <div className="w-28 shrink-0">
            <Skeleton aspect={4 / 5} r={12} />
          </div>
          <div className="flex flex-1 flex-col gap-2 pt-1">
            <SkeletonLine w={64} h={10} />
            <SkeletonLine w="100%" h={14} />
            <SkeletonLine w={120} h={14} />
            <SkeletonLine w={140} h={10} />
            <SkeletonLine w={80} h={14} />
          </div>
        </div>
      ))}
    </div>
  );
}

function NoResults({ q, related, onSearch }: { q: string; related: Json | null; onSearch: (q: string) => void }) {
  const t = useT();
  const trending = useTrending();
  const completions = strings(related?.completions).slice(0, 3);
  const cats = list(related, 'categories').slice(0, 3);
  const has = completions.length + cats.length + trending.length > 0;
  return (
    <div className="pb-8">
      <EmptyState title={t('search.noMatch.title', { q })} body={t('search.noMatch.body')} icon={Ic.search} className="pt-12" />
      {has && (
        <>
          <SectionLabel>{t('search.try')}</SectionLabel>
          <div className="flex flex-wrap gap-2 px-5 md:px-0">
            {completions.map((c) => (
              <ChoiceChip key={`c-${c}`} label={c} selected={false} leading={<Icon icon={Ic.search} size={14} className="text-muted" />} onPress={() => onSearch(c)} />
            ))}
            {cats.map((c) => (
              <NavLink key={`k-${str(c, 'id')}`} href={categoryHref(str(c, 'slug'), str(c, 'name'))} className="press inline-flex min-h-10 items-center gap-2 rounded-full border border-hairline bg-surface px-4 py-2 text-ink">
                <Icon icon={Ic.layoutGrid} size={14} className="text-muted" />
                <span className="t-title-s" style={{ fontWeight: 500 }}>{str(c, 'name')}</span>
              </NavLink>
            ))}
            {trending.slice(0, 5).map((x) => (
              <ChoiceChip key={`t-${x}`} label={x} selected={false} leading={<Icon icon={Ic.flame} size={14} className="text-accent" />} onPress={() => onSearch(x)} />
            ))}
          </div>
        </>
      )}
    </div>
  );
}

/* ================================================================ filter bar & sheets */

const PRICE_KEYS = new Set(['minPrice', 'maxPrice']);
const currencyOf = (page: Json | undefined) => str(obj(list(page, 'items')[0], 'price'), 'currency', 'TZS');

function priceLabel(f: Record<string, string[]>, cur: string) {
  const lo = Number(f.minPrice?.[0]);
  const hi = Number(f.maxPrice?.[0]);
  return [f.minPrice ? formatMoney(lo, cur) : null, f.maxPrice ? formatMoney(hi, cur) : null].filter(Boolean).join(' – ');
}

/** Words the API read as filters ("Black ×"), Filters, Sort, the active filters, and the list/grid toggle. */
function ResultsBar({ args, view, onView, onArgs, t }: { args: Args; view: 'list' | 'grid'; onView: (v: 'list' | 'grid') => void; onArgs: (a: Args) => void; t: T }) {
  const q = useSearchResults(args);
  const page = q.data?.pages[0];
  const understood = list(page, 'understood');
  const f = args.filters;
  const active = Object.entries(f).flatMap(([k, vs]) => (PRICE_KEYS.has(k) ? [] : vs.map((v) => [k, v] as const)));
  const labels = new Map(list(page, 'facets').flatMap((fc) => list(fc, 'values').map((v) => [`${str(fc, 'key')}:${str(v, 'value')}`, str(v, 'label')] as const)));
  const xIcon = <Icon icon={Ic.x} size={12} />;
  const dense = '!min-h-9 !px-3 !py-1.5';
  return (
    <div className="flex items-center">
      <div className="sw-rail min-w-0 flex-1 gap-2 px-5 py-2 md:px-0" role="toolbar" aria-label={t('search.filters')}>
        {understood.map((u) => (
          <ChoiceChip key={str(u, 'key')} className={dense} label={str(u, 'label')} ariaLabel={t('search.removeFilter', { label: str(u, 'label') })} selected leading={xIcon} onPress={() => onArgs({ ...args, noParse: [...args.noParse, str(u, 'key')] })} />
        ))}
        <ChoiceChip className={dense} label={t('search.filters')} selected={Object.keys(f).length > 0} leading={<Icon icon={Ic.slidersHorizontal} size={14} />} onPress={() => void openFilters(args, page, onArgs, t)} />
        <ChoiceChip className={dense} label={args.sort ? t(`sort.${args.sort}`) : t('search.sort')} selected={!!args.sort} leading={<Icon icon={Ic.arrowUpDown} size={14} />} onPress={() => void openSort(args, onArgs, t)} />
        {(f.minPrice || f.maxPrice) && (
          <ChoiceChip
            className={dense}
            label={priceLabel(f, currencyOf(page))}
            selected
            leading={xIcon}
            onPress={() => {
              const { minPrice: _a, maxPrice: _b, ...rest } = f;
              onArgs({ ...args, filters: rest });
            }}
          />
        )}
        {active.map(([k, v]) => (
          <ChoiceChip
            key={`${k}:${v}`}
            className={dense}
            label={k === 'inStock' ? t('filter.availability') : (labels.get(`${k}:${v}`) ?? v)}
            selected
            leading={xIcon}
            onPress={() => {
              const n = { ...f, [k]: f[k]!.filter((x) => x !== v) };
              if (!n[k]!.length) delete n[k];
              onArgs({ ...args, filters: n });
            }}
          />
        ))}
      </div>
      <SwIconButton icon={view === 'list' ? Ic.layoutGrid : Ic.listFilter} label={view === 'list' ? t('search.viewGrid') : t('search.viewList')} onPress={() => onView(view === 'list' ? 'grid' : 'list')} className="mr-3 md:mr-0" />
    </div>
  );
}

async function openSort(args: Args, onArgs: (a: Args) => void, t: T) {
  await openSheet(
    (close) => (
      <div className="px-5 pb-6">
        {SORTS.map((k) => (
          <button
            key={k}
            type="button"
            onClick={() => {
              onArgs({ ...args, sort: k === 'relevance' ? null : k });
              close();
            }}
            className="flex h-[52px] w-full items-center text-left"
          >
            <span className="t-body-m flex-1 text-ink">{t(`sort.${k}`)}</span>
            {(args.sort ?? 'relevance') === k && <Icon icon={Ic.check} size={18} />}
          </button>
        ))}
      </div>
    ),
    { title: t('search.sort') },
  );
}

/** Built from this search's facets (with counts): category, brand, sizes, colours, shades, attributes, price, stock. */
async function openFilters(args: Args, page: Json | undefined, onArgs: (a: Args) => void, t: T) {
  await openSheet((close) => <FilterSheet args={args} page={page} t={t} onApply={(f) => (onArgs({ ...args, filters: f }), close())} />, { title: t('search.filters'), expand: true });
}

function FilterSheet({ args, page, onApply, t }: { args: Args; page: Json | undefined; onApply: (f: Record<string, string[]>) => void; t: T }) {
  const [draft, setDraft] = useState<Record<string, string[]>>(() => Object.fromEntries(Object.entries(args.filters).map(([k, v]) => [k, [...v]])));
  const facets = list(page, 'facets');
  const range = obj(page, 'priceRange');
  const cur = currencyOf(page);
  const on = (k: string, v: string) => draft[k]?.includes(v) ?? false;
  const toggle = (k: string, v: string, single = false) =>
    setDraft((d) => {
      const l = d[k] ?? [];
      return { ...d, [k]: l.includes(v) ? l.filter((x) => x !== v) : single ? [v] : [...l, v] };
    });
  const title = (fc: Json) => ({ category: t('filter.category'), brand: t('filter.brand'), sizes: t('filter.size'), colors: t('filter.color'), shades: t('filter.shade') })[str(fc, 'key')] ?? str(fc, 'label');
  const lo = int(range, 'min');
  const hi = int(range, 'max');
  const step = Math.max(1000, Math.round((hi - lo) / 50));
  const selLo = Math.min(Math.max(Number(draft.minPrice?.[0] ?? lo) || lo, lo), hi);
  const selHi = Math.min(Math.max(Number(draft.maxPrice?.[0] ?? hi) || hi, selLo), hi);
  const setPrice = (a: number, b: number) =>
    setDraft((d) => {
      const n = { ...d };
      if (a <= lo) delete n.minPrice;
      else n.minPrice = [String(a)];
      if (b >= hi) delete n.maxPrice;
      else n.maxPrice = [String(b)];
      return n;
    });
  const pct = (v: number) => ((v - lo) / Math.max(1, hi - lo)) * 100;
  const thumb = 'pointer-events-none absolute inset-0 h-full w-full appearance-none bg-transparent [&::-moz-range-thumb]:pointer-events-auto [&::-moz-range-thumb]:size-6 [&::-moz-range-thumb]:rounded-full [&::-moz-range-thumb]:border [&::-moz-range-thumb]:border-hairline [&::-moz-range-thumb]:bg-surface [&::-webkit-slider-thumb]:pointer-events-auto [&::-webkit-slider-thumb]:size-6 [&::-webkit-slider-thumb]:appearance-none [&::-webkit-slider-thumb]:rounded-full [&::-webkit-slider-thumb]:border [&::-webkit-slider-thumb]:border-hairline [&::-webkit-slider-thumb]:bg-surface [&::-webkit-slider-thumb]:shadow-[0_1px_4px_rgba(0,0,0,.25)]';
  const sheetLabel = 't-label pb-3 pt-6 text-muted';
  return (
    <div className="flex flex-col">
      <div className="px-5">
        {facets
          .filter((fc) => list(fc, 'values').length)
          .map((fc) => {
            const k = str(fc, 'key');
            return (
              <section key={k}>
                <h3 className={sheetLabel}>{title(fc)}</h3>
                <div className="flex flex-wrap gap-2">
                  {list(fc, 'values').map((v) => {
                    const val = str(v, 'value');
                    const sel = on(k, val);
                    return (
                      <ChoiceChip
                        key={val}
                        className="!min-h-9 !px-3 !py-1.5"
                        label={str(v, 'label') || val}
                        trailing={<span className={cn('t-caption', sel ? 'opacity-70' : 'text-muted')}>{int(v, 'count')}</span>}
                        selected={sel}
                        leading={strN(v, 'hex') ? <span className="size-3 rounded-full border border-hairline" style={{ background: hexColor(strN(v, 'hex')) ?? undefined }} /> : undefined}
                        onPress={() => toggle(k, val, k === 'category')}
                      />
                    );
                  })}
                </div>
              </section>
            );
          })}
        {hi > lo && (
          <section>
            <h3 className={sheetLabel}>{t('filter.price')}</h3>
            <p className="t-body-s text-ink">
              {formatMoney(selLo, cur)} – {formatMoney(selHi, cur)}
            </p>
            <div className="relative mt-2 h-8">
              <span className="absolute inset-x-0 top-1/2 h-0.5 -translate-y-1/2 rounded-full bg-hairline" />
              <span className="absolute top-1/2 h-0.5 -translate-y-1/2 rounded-full bg-ink" style={{ left: `${pct(selLo)}%`, right: `${100 - pct(selHi)}%` }} />
              <input type="range" aria-label={`${t('filter.price')} min`} className={thumb} min={lo} max={hi} step={step} value={selLo} onChange={(e) => setPrice(Math.min(Number(e.target.value), selHi), selHi)} />
              <input type="range" aria-label={`${t('filter.price')} max`} className={thumb} min={lo} max={hi} step={step} value={selHi} onChange={(e) => setPrice(selLo, Math.max(Number(e.target.value), selLo))} />
            </div>
          </section>
        )}
        <h3 className={sheetLabel}>{t('filter.availability')}</h3>
        <div className="flex items-center">
          <span className="t-body-m flex-1">{t('filter.availability')}</span>
          <Switch checked={on('inStock', 'true')} onChange={() => toggle('inStock', 'true')} label={t('filter.availability')} />
        </div>
      </div>
      <div className="sticky bottom-0 mt-6 flex gap-3 border-t border-hairline bg-surface px-5 py-4">
        <SwButton label={t('search.clearAll')} variant="ghost" onPress={() => setDraft({})} />
        <div className="flex-1">
          <SwButton label={t('search.apply')} large expand onPress={() => onApply(Object.fromEntries(Object.entries(draft).filter(([, v]) => v.length)))} />
        </div>
      </div>
    </div>
  );
}
