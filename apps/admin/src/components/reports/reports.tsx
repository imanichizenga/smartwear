'use client';

import { useMemo, useState } from 'react';
import { useQuery } from '@tanstack/react-query';
import { AnimatePresence, motion } from 'motion/react';
import { Area, AreaChart, Bar, BarChart, CartesianGrid, ResponsiveContainer, Tooltip, XAxis, YAxis } from 'recharts';
import { Download, MapPin, Plus, Search as SearchIcon, Star } from 'lucide-react';
import { toast } from 'sonner';
import { LoaderA } from '@/components/brand/LoaderA';
import { AppLink } from '@/components/ui/app-link';
import { ActionButton, Button } from '@/components/ui/button';
import { Input } from '@/components/ui/field';
import { Meter, Rise, Tabs } from '@/components/ui/kit';
import { Card, CardHeader, EmptyState, PageHeader, Stat } from '@/components/ui/primitives';
import { api } from '@/lib/api';
import { cn } from '@/lib/cn';
import { fmtMoney, fmtNum, fmtPct, titleCase } from '@/lib/format';
import { PAYMENT_LABEL } from '@/lib/ops';
import { downloadApiFile } from '@/lib/upload';

type Report = 'sales' | 'products' | 'riders' | 'delivery-times' | 'heatmap' | 'search' | 'funnel' | 'maps-quality';
const iso = (d: Date) => d.toISOString().slice(0, 10);
const daysAgo = (n: number) => iso(new Date(Date.now() - n * 86_400_000));
const short = (s: string) => new Intl.DateTimeFormat('en-GB', { day: 'numeric', month: 'short' }).format(new Date(s));
const compact = (n: number) => new Intl.NumberFormat('en', { notation: 'compact', maximumFractionDigits: 1 }).format(n);
const axis = { tickLine: false, axisLine: false, tick: { fill: 'var(--sw-muted)', fontSize: 11 } } as const;

function ChartTip({ active, payload, label, money, currency }: { active?: boolean; payload?: { value: number; name: string }[]; label?: string; money?: boolean; currency: string }) {
  if (!active || !payload?.length) return null;
  return (
    <div className="rounded-sm border border-hairline bg-surface px-3 py-2 text-xs shadow-floating">
      <div className="font-semibold">{label && /^\d{4}-/.test(label) ? short(label) : label}</div>
      {payload.map((p) => <div key={p.name} className="tabular">{money ? fmtMoney(p.value, currency) : fmtNum(p.value)}</div>)}
    </div>
  );
}

export function ReportsWorkspace({ currency }: { currency: string }) {
  const [report, setReport] = useState<Report>('sales');
  const [range, setRange] = useState({ from: daysAgo(29), to: iso(new Date()) });
  const preset = (n: number) => setRange({ from: daysAgo(n - 1), to: iso(new Date()) });
  const q = useQuery({ queryKey: ['report', report, range], queryFn: () => api<Record<string, unknown> & { rows: Record<string, unknown>[] }>(`/admin/reports/${report}`, { query: range }), placeholderData: (p, prevQ) => (prevQ?.queryKey[1] === report ? p : undefined) });
  const exportCsv = () => downloadApiFile(`/admin/reports/${report}?from=${range.from}&to=${range.to}&format=csv`, `${report}.csv`).catch(() => toast.error('Nothing to export for this range'));
  const span = Math.round((new Date(range.to).getTime() - new Date(range.from).getTime()) / 86_400_000) + 1;

  return (
    <>
      <PageHeader title="Reports" description="Sales, products, riders and delivery performance for any date range. Every table exports to CSV."
        actions={report !== 'heatmap' && <ActionButton variant="secondary" icon={<Download strokeWidth={1.5} />} onAction={exportCsv}>Export CSV</ActionButton>} />
      <Card className="mb-4 overflow-hidden">
        <div className="flex flex-wrap items-center gap-2 px-3">
          <Tabs id="reports" className="flex-none max-w-full" value={report} onChange={setReport} tabs={[{ key: 'sales', label: 'Sales' }, { key: 'products', label: 'Products' }, { key: 'riders', label: 'Riders' }, { key: 'delivery-times', label: 'Delivery times' }, { key: 'heatmap', label: 'Demand map' }, { key: 'search', label: 'Search' }, { key: 'funnel', label: 'Funnel' }, { key: 'maps-quality', label: 'Maps quality' }]} />
          {report === 'maps-quality' ? <p className="py-2 text-[12.5px] text-muted">Last 7 and 30 days, each against the period before.</p> : <div className="flex flex-wrap items-center gap-1.5 py-2">
            {[7, 30, 90].map((n) => <button key={n} type="button" onClick={() => preset(n)} className={cn('h-8 rounded-full px-3 text-[12.5px] font-semibold transition-colors', span === n && range.to === iso(new Date()) ? 'bg-ink text-on-ink' : 'text-muted hover:bg-ink/5')}>{n}d</button>)}
            <Input type="date" value={range.from} max={range.to} onChange={(e) => setRange({ ...range, from: e.target.value })} className="h-8 w-36 [&_input]:h-8" aria-label="From" />
            <span className="text-muted">–</span>
            <Input type="date" value={range.to} min={range.from} onChange={(e) => setRange({ ...range, to: e.target.value })} className="h-8 w-36 [&_input]:h-8" aria-label="To" />
          </div>}
        </div>
      </Card>
      <AnimatePresence mode="wait">
        <motion.div key={report} initial={{ opacity: 0, y: 6 }} animate={{ opacity: 1, y: 0 }} exit={{ opacity: 0 }} transition={{ duration: 0.2 }}>
          {!q.data ? <div className="flex justify-center py-24"><LoaderA size="lg" /></div> : (
            <div className={cn('transition-opacity', q.isFetching && 'opacity-60')}>
              {report === 'sales' && <Sales d={fillDays(q.data as never, range)} currency={currency} />}
              {report === 'products' && <Products d={q.data as never} currency={currency} />}
              {report === 'riders' && <Riders d={q.data as never} currency={currency} />}
              {report === 'delivery-times' && <Times d={q.data as never} />}
              {report === 'heatmap' && <Heat d={q.data as never} />}
              {report === 'search' && <SearchReport d={q.data as never} />}
              {report === 'funnel' && <Funnel d={q.data as never} />}
              {report === 'maps-quality' && <MapsQuality d={q.data as never} />}
            </div>
          )}
        </motion.div>
      </AnimatePresence>
    </>
  );
}

/** The API only returns days with sales; pad the range with zero days so the chart reads as a timeline. */
function fillDays<T extends { rows: { date: string }[] }>(d: T, range: { from: string; to: string }): T {
  const have = new Map(d.rows.map((r) => [r.date, r]));
  const rows: T['rows'] = [];
  for (let t = new Date(`${range.from}T00:00:00Z`).getTime(), end = new Date(`${range.to}T00:00:00Z`).getTime(); t <= end; t += 86_400_000) {
    const k = new Date(t).toISOString().slice(0, 10);
    rows.push(have.get(k) ?? ({ date: k, orders: 0, revenue: 0, discount: 0, delivery: 0, tax: 0 } as T['rows'][number]));
  }
  return { ...d, rows };
}

function Sales({ d, currency }: { d: { rows: { date: string; orders: number; revenue: number; discount: number; delivery: number; tax: number }[]; byCustomerType: { customer_type: string; revenue: number; orders: number }[]; byPayment: { payment_method: string; revenue: number; orders: number }[] }; currency: string }) {
  const t = d.rows.reduce((a, r) => ({ revenue: a.revenue + r.revenue, orders: a.orders + r.orders, discount: a.discount + r.discount, delivery: a.delivery + r.delivery }), { revenue: 0, orders: 0, discount: 0, delivery: 0 });
  const split = (rows: { revenue: number }[]) => rows.reduce((a, r) => a + (r.revenue ?? 0), 0) || 1;
  return (
    <div className="grid gap-4">
      <div className="grid grid-cols-2 gap-3 lg:grid-cols-4">
        <Stat label="Revenue" value={fmtMoney(t.revenue, currency)} />
        <Stat label="Orders" value={fmtNum(t.orders)} />
        <Stat label="Average order" value={fmtMoney(t.orders ? Math.round(t.revenue / t.orders) : 0, currency)} />
        <Stat label="Discounts given" value={fmtMoney(t.discount, currency)} hint={`${fmtMoney(t.delivery, currency)} delivery fees`} />
      </div>
      <Card>
        <CardHeader title="Revenue by day" />
        <div className="h-72 p-4">
          {t.orders === 0 ? <EmptyState title="No sales in this range" /> : (
            <ResponsiveContainer>
              <AreaChart data={d.rows} margin={{ top: 8, right: 8, left: 0, bottom: 0 }}>
                <defs><linearGradient id="rev" x1="0" y1="0" x2="0" y2="1"><stop offset="0%" stopColor="var(--sw-accent)" stopOpacity={0.35} /><stop offset="100%" stopColor="var(--sw-accent)" stopOpacity={0} /></linearGradient></defs>
                <CartesianGrid vertical={false} stroke="var(--sw-hairline)" />
                <XAxis dataKey="date" tickFormatter={short} minTickGap={24} {...axis} />
                <YAxis tickFormatter={compact} width={44} {...axis} />
                <Tooltip content={<ChartTip money currency={currency} />} cursor={{ stroke: 'var(--sw-hairline)' }} />
                <Area dataKey="revenue" name="Revenue" type="monotone" stroke="var(--sw-ink)" strokeWidth={1.75} fill="url(#rev)" animationDuration={700} />
              </AreaChart>
            </ResponsiveContainer>
          )}
        </div>
      </Card>
      <div className="grid gap-4 md:grid-cols-2">
        {([['Retail vs wholesale', d.byCustomerType.map((r) => ({ k: r.customer_type === 'WHOLESALE' ? 'Wholesale' : 'Retail', ...r }))], ['By payment method', d.byPayment.map((r) => ({ k: PAYMENT_LABEL[r.payment_method] ?? titleCase(r.payment_method), ...r }))]] as const).map(([title, rows]) => (
          <Card key={title}>
            <CardHeader title={title} />
            <ul className="grid gap-4 p-5">
              {rows.length === 0 && <li className="text-sm text-muted">No data</li>}
              {rows.map((r) => (
                <li key={r.k}>
                  <div className="mb-1.5 flex justify-between text-[13px]"><span className="font-semibold">{r.k}</span><span className="tabular text-muted">{fmtMoney(r.revenue, currency)} · {fmtNum(r.orders)} orders</span></div>
                  <Meter value={r.revenue} max={split(rows)} tone={r.k === 'Wholesale' ? 'accent' : 'ink'} />
                </li>
              ))}
            </ul>
          </Card>
        ))}
      </div>
    </div>
  );
}

function Products({ d, currency }: { d: { rows: { product_id: string | null; title: string; brand: string; units: number; revenue: number; wholesaleUnits: number }[]; byRoot: { root: string; revenue: number }[] }; currency: string }) {
  const roots = [...d.byRoot].filter((r) => r.revenue > 0).sort((a, b) => b.revenue - a.revenue);
  const max = d.rows[0]?.revenue ?? 1;
  return (
    <div className="grid gap-4 lg:grid-cols-[1fr_360px]">
      <Card className="overflow-hidden">
        <CardHeader title="Best sellers" description="By revenue, with the share sold at wholesale prices." />
        {d.rows.length === 0 ? <EmptyState title="Nothing sold in this range" /> : (
          <ul className="divide-y divide-hairline">
            {d.rows.slice(0, 50).map((r, i) => (
              <Rise as="li" i={i} key={`${r.product_id}-${i}`} className="grid grid-cols-[28px_1fr_auto] items-center gap-3 px-5 py-3">
                <span className="font-display text-lg text-muted tabular">{i + 1}</span>
                <div className="min-w-0">
                  {r.product_id ? <AppLink href={`/products/${r.product_id}`} className="truncate text-sm font-semibold hover:underline">{r.title}</AppLink> : <span className="text-sm font-semibold">{r.title}</span>}
                  <div className="mt-1 flex items-center gap-2"><Meter value={r.revenue} max={max} /><span className="shrink-0 text-xs text-muted">{r.brand}</span></div>
                </div>
                <div className="text-right"><div className="text-sm font-semibold tabular">{fmtMoney(r.revenue, currency)}</div><div className="text-xs text-muted tabular">{fmtNum(r.units)} units{r.wholesaleUnits ? ` · ${fmtNum(r.wholesaleUnits)} bulk` : ''}</div></div>
              </Rise>
            ))}
          </ul>
        )}
      </Card>
      <Card>
        <CardHeader title="By department" />
        <div className="h-80 p-4">
          <ResponsiveContainer>
            <BarChart data={roots} layout="vertical" margin={{ left: 8, right: 16 }}>
              <XAxis type="number" hide />
              <YAxis type="category" dataKey="root" width={110} {...axis} />
              <Tooltip content={<ChartTip money currency={currency} />} cursor={{ fill: 'var(--sw-ink)', fillOpacity: 0.04 }} />
              <Bar dataKey="revenue" name="Revenue" fill="var(--sw-ink)" radius={[0, 4, 4, 0]} maxBarSize={18} animationDuration={700} />
            </BarChart>
          </ResponsiveContainer>
        </div>
      </Card>
    </div>
  );
}

function Riders({ d, currency }: { d: { rows: { riderId: string; name: string; deliveries: number; earnings: number; avgMinutes: number | null; rating: number; acceptance: number | null }[] }; currency: string }) {
  const max = Math.max(1, ...d.rows.map((r) => r.deliveries));
  return (
    <Card className="overflow-hidden">
      <CardHeader title="Rider performance" description="Deliveries completed in the range, average accept-to-delivered time and offer acceptance." />
      {d.rows.length === 0 ? <EmptyState title="No riders yet" /> : (
        <div className="overflow-x-auto">
          <table className="w-full min-w-[760px] text-sm">
            <thead><tr className="label-caps border-b border-hairline text-left text-muted"><th className="px-5 py-3 font-semibold">Rider</th><th className="w-64 px-3 py-3 font-semibold">Deliveries</th><th className="px-3 py-3 text-right font-semibold">Avg time</th><th className="px-3 py-3 text-right font-semibold">Acceptance</th><th className="px-3 py-3 text-right font-semibold">Rating</th><th className="px-5 py-3 text-right font-semibold">Earnings</th></tr></thead>
            <tbody className="divide-y divide-hairline">
              {d.rows.map((r, i) => (
                <Rise as="tr" i={i} key={r.riderId}>
                  <td className="px-5 py-3"><AppLink href={`/riders/${r.riderId}`} className="font-semibold hover:underline">{r.name}</AppLink></td>
                  <td className="px-3 py-3"><div className="flex items-center gap-2"><span className="w-8 text-right tabular">{fmtNum(r.deliveries)}</span><Meter value={r.deliveries} max={max} /></div></td>
                  <td className="px-3 py-3 text-right tabular">{r.avgMinutes != null ? `${r.avgMinutes} min` : '—'}</td>
                  <td className={cn('px-3 py-3 text-right tabular', r.acceptance != null && r.acceptance < 60 && 'text-warning')}>{fmtPct(r.acceptance, 0)}</td>
                  <td className="px-3 py-3 text-right"><span className="inline-flex items-center gap-1 tabular"><Star className="size-3 fill-accent text-accent" strokeWidth={0} />{r.rating.toFixed(1)}</span></td>
                  <td className="px-5 py-3 text-right font-semibold tabular">{fmtMoney(r.earnings, currency)}</td>
                </Rise>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </Card>
  );
}

function Times({ d }: { d: { rows: { bucket: string; orders: number }[]; onTimeRate: number | null; total: number } }) {
  return (
    <div className="grid gap-4 lg:grid-cols-[280px_1fr]">
      <div className="grid content-start gap-3">
        <Stat label="On time" value={fmtPct(d.onTimeRate, 0)} hint="Delivered by the promised time" tone={d.onTimeRate != null && d.onTimeRate < 85 ? 'warning' : 'success'} />
        <Stat label="Deliveries" value={fmtNum(d.total)} />
      </div>
      <Card>
        <CardHeader title="Order to door" description="Minutes from placing the order to delivery." />
        <div className="h-72 p-4">
          <ResponsiveContainer>
            <BarChart data={d.rows} margin={{ top: 8, right: 8, left: 0, bottom: 0 }}>
              <CartesianGrid vertical={false} stroke="var(--sw-hairline)" />
              <XAxis dataKey="bucket" {...axis} />
              <YAxis allowDecimals={false} width={32} {...axis} />
              <Tooltip content={<ChartTip currency="" />} cursor={{ fill: 'var(--sw-ink)', fillOpacity: 0.04 }} />
              <Bar dataKey="orders" name="Orders" fill="var(--sw-ink)" radius={[4, 4, 0, 0]} maxBarSize={48} animationDuration={700} />
            </BarChart>
          </ResponsiveContainer>
        </div>
      </Card>
    </div>
  );
}

/** Density grid of delivery destinations — works without a maps key and never shows an exact address. */
function Heat({ d }: { d: { rows: { lat: number; lng: number; weight: number }[] } }) {
  const cells = useMemo(() => {
    if (!d.rows.length) return null;
    const lats = d.rows.map((r) => r.lat), lngs = d.rows.map((r) => r.lng);
    const b = { s: Math.min(...lats), n: Math.max(...lats), w: Math.min(...lngs), e: Math.max(...lngs) };
    const pad = 0.01;
    b.s -= pad; b.n += pad; b.w -= pad; b.e += pad;
    const cols = 28, rows = Math.max(12, Math.round(cols * ((b.n - b.s) / (b.e - b.w || 1))));
    const grid = new Map<string, number>();
    for (const r of d.rows) {
      const c = Math.min(cols - 1, Math.floor(((r.lng - b.w) / (b.e - b.w)) * cols));
      const rr = Math.min(rows - 1, Math.floor(((b.n - r.lat) / (b.n - b.s)) * rows));
      grid.set(`${c}:${rr}`, (grid.get(`${c}:${rr}`) ?? 0) + r.weight);
    }
    const max = Math.max(...grid.values());
    return { cols, rows, max, list: [...grid.entries()].map(([k, v]) => { const [c, r] = k.split(':').map(Number); return { c: c!, r: r!, v }; }).sort((a, z) => z.v - a.v) };
  }, [d.rows]);
  if (!cells) return <Card><EmptyState icon={<MapPin />} title="No deliveries in this range" /></Card>;
  return (
    <div className="grid gap-4 lg:grid-cols-[1fr_280px]">
      <Card className="overflow-hidden p-4">
        <svg viewBox={`0 0 ${cells.cols} ${cells.rows}`} className="w-full rounded-sm bg-canvas" role="img" aria-label="Delivery demand density">
          {Array.from({ length: cells.cols + 1 }, (_, i) => <line key={`v${i}`} x1={i} x2={i} y1={0} y2={cells.rows} stroke="var(--sw-hairline)" strokeWidth={0.02} />)}
          {Array.from({ length: cells.rows + 1 }, (_, i) => <line key={`h${i}`} y1={i} y2={i} x1={0} x2={cells.cols} stroke="var(--sw-hairline)" strokeWidth={0.02} />)}
          {cells.list.map((x, i) => (
            <motion.circle key={`${x.c}:${x.r}`} cx={x.c + 0.5} cy={x.r + 0.5} fill="var(--sw-accent)" initial={{ r: 0, opacity: 0 }} animate={{ r: 0.25 + 0.75 * Math.sqrt(x.v / cells.max), opacity: 0.25 + 0.7 * (x.v / cells.max) }} transition={{ delay: Math.min(i, 60) * 0.008, type: 'spring', stiffness: 200, damping: 18 }} />
          ))}
        </svg>
      </Card>
      <Card>
        <CardHeader title="Hotspots" description="Busiest cells (~1 km)." />
        <ul className="divide-y divide-hairline">
          {cells.list.slice(0, 8).map((x, i) => (
            <li key={i} className="flex items-center gap-3 px-5 py-2.5 text-[13px]"><span className="size-2.5 rounded-full bg-accent" style={{ opacity: 0.3 + 0.7 * (x.v / cells.max) }} /><span className="flex-1">Cell {String.fromCharCode(65 + (x.c % 26))}{x.r + 1}</span><span className="tabular text-muted">{fmtNum(x.v)} orders</span></li>
          ))}
        </ul>
      </Card>
    </div>
  );
}

/* ------------------------------------------------------------ search */
interface SearchData { rows: { query: string; searches: number; clicks: number; ctr: number }[]; zero: { query: string; searches: number }[]; totals: { searches: number; clicks: number; ctr: number | null; zeroResults: number }; days: number }

const FUNNEL_LABELS: Record<string, string> = { product_view: 'Viewed a product', add_to_bag: 'Added to bag', checkout_opened: 'Opened checkout', order_placed: 'Placed an order', order_paid: 'Paid' };
interface FunnelData {
  steps: { event: string; count: number; fromPrevious: number | null; fromStart: number | null }[];
  extra: { categories_menu_opened: number; search_no_results: number; tracking_opened: number };
  byPlatform: Record<string, Record<string, number>>;
  enabled: boolean;
}

/** M10 §6 — the shopping funnel, from daily counters only (no people, devices or IPs). */
function Funnel({ d }: { d: FunnelData }) {
  const max = Math.max(1, ...d.steps.map((s) => s.count));
  return (
    <div className="grid gap-4" data-funnel>
      {!d.enabled && <Card className="px-5 py-4 text-[13px] text-muted">Funnel counting is off — switch it on in Settings → Launch. Older days still show.</Card>}
      <Card className="overflow-hidden">
        <CardHeader title="Shopping funnel" description="How many times each step happened in this range, and how many carried on to the next. Counts only — nothing about who." />
        <ol className="divide-y divide-hairline">
          {d.steps.map((s, i) => {
            const p = d.byPlatform[s.event] ?? {};
            return (
              <Rise as="li" i={i} key={s.event} className="grid grid-cols-[28px_1fr_auto] items-center gap-3 px-5 py-3.5">
                <span className="font-display text-lg text-muted tabular">{i + 1}</span>
                <div className="min-w-0">
                  <div className="flex items-baseline gap-2 text-sm font-semibold">{FUNNEL_LABELS[s.event] ?? s.event}
                    <span className="text-xs font-normal text-subtle">{['app', 'web', 'server'].filter((k) => p[k]).map((k) => `${k === 'server' ? 'all' : k} ${fmtNum(p[k])}`).join(' · ')}</span>
                  </div>
                  <div className="mt-1.5"><Meter value={s.count} max={max} tone={i === d.steps.length - 1 ? 'accent' : 'ink'} /></div>
                </div>
                <div className="text-right"><div className="text-sm font-semibold tabular">{fmtNum(s.count)}</div><div className="text-xs text-muted tabular">{s.fromPrevious == null ? (i === 0 ? 'start' : '—') : `${fmtPct(s.fromPrevious)} of previous`}</div></div>
              </Rise>
            );
          })}
        </ol>
      </Card>
      <div className="grid grid-cols-1 gap-4 sm:grid-cols-3">
        <Stat label="Categories menu opened" value={fmtNum(d.extra.categories_menu_opened)} />
        <Stat label="Searches with no results" value={fmtNum(d.extra.search_no_results)} tone={d.extra.search_no_results ? 'warning' : undefined} hint={d.extra.search_no_results ? 'See the Search tab' : undefined} />
        <Stat label="Tracking opened" value={fmtNum(d.extra.tracking_opened)} />
      </div>
    </div>
  );
}

function SearchReport({ d }: { d: SearchData }) {
  const max = d.rows[0]?.searches ?? 1;
  return (
    <div className="grid gap-4">
      <div className="grid grid-cols-2 gap-4 lg:grid-cols-4">
        <Stat label="Searches" value={fmtNum(d.totals.searches)} hint={`Last ${d.days} days`} />
        <Stat label="Opened a product" value={fmtNum(d.totals.clicks)} />
        <Stat label="Click-through" value={d.totals.ctr == null ? '—' : fmtPct(d.totals.ctr)} />
        <Stat label="No results" value={fmtNum(d.totals.zeroResults)} tone={d.totals.zeroResults ? 'warning' : undefined} hint={d.totals.zeroResults ? 'Add synonyms below' : undefined} />
      </div>
      <div className="grid gap-4 lg:grid-cols-[1fr_420px]">
        <Card className="overflow-hidden">
          <CardHeader title="Top searches" description="What shoppers searched for, and how often they opened a result." />
          {d.rows.length === 0 ? <EmptyState icon={<SearchIcon />} title="No searches in this range" /> : (
            <ul className="divide-y divide-hairline">
              {d.rows.map((r, i) => (
                <Rise as="li" i={i} key={r.query} className="grid grid-cols-[28px_1fr_auto] items-center gap-3 px-5 py-3">
                  <span className="font-display text-lg text-muted tabular">{i + 1}</span>
                  <div className="min-w-0">
                    <div className="truncate text-sm font-semibold">{r.query}</div>
                    <div className="mt-1"><Meter value={r.searches} max={max} /></div>
                  </div>
                  <div className="text-right"><div className="text-sm font-semibold tabular">{fmtNum(r.searches)}</div><div className="text-xs text-muted tabular">{fmtPct(r.ctr)} opened</div></div>
                </Rise>
              ))}
            </ul>
          )}
        </Card>
        <Card className="overflow-hidden">
          <CardHeader title="No results" description="Teach search what these words mean: add a synonym and they find pieces right away." />
          {d.zero.length === 0 ? <EmptyState title="Every search found something" /> : (
            <ul className="divide-y divide-hairline">{d.zero.map((r) => <ZeroRow key={r.query} row={r} />)}</ul>
          )}
        </Card>
      </div>
    </div>
  );
}

function ZeroRow({ row }: { row: { query: string; searches: number } }) {
  const [open, setOpen] = useState(false);
  const [means, setMeans] = useState('');
  const [done, setDone] = useState(false);
  const save = async () => {
    if (!means.trim()) return;
    try {
      await api('/admin/search/synonyms', { body: { terms: [row.query, means.trim()] } });
      toast.success(`“${row.query}” now also finds “${means.trim()}”`);
      setDone(true);
      setOpen(false);
    } catch {
      toast.error('Could not add the synonym');
    }
  };
  return (
    <li className="px-5 py-3">
      <div className="flex items-center gap-3">
        <div className="min-w-0 flex-1"><div className="truncate text-sm font-semibold">{row.query}</div><div className="text-xs text-muted tabular">{fmtNum(row.searches)} {row.searches === 1 ? 'search' : 'searches'}</div></div>
        {done ? <span className="text-xs font-semibold text-success">Synonym added</span> : !open && <Button size="sm" variant="secondary" icon={<Plus strokeWidth={1.5} />} onClick={() => setOpen(true)}>Add synonym</Button>}
      </div>
      {open && (
        <div className="mt-2 flex items-center gap-2">
          <Input autoFocus value={means} onChange={(e) => setMeans(e.target.value)} onKeyDown={(e) => { if (e.key === 'Enter') void save(); }} placeholder="Means the same as… (e.g. dress)" aria-label={`Synonym for ${row.query}`} className="h-9 flex-1 [&_input]:h-9" />
          <ActionButton size="sm" onAction={save}>Save</ActionButton>
          <Button size="sm" variant="ghost" onClick={() => setOpen(false)}>Cancel</Button>
        </div>
      )}
    </li>
  );
}

/* ------------------------------------------------------------------ Maps quality (Maps §8) */

type QualityMetric = {
  key: string; group: 'location' | 'search' | 'routes' | 'reliability'; label: string; unit: string; better: 'up' | 'down'; hint: string;
  d7: number | null; prev7: number | null; d30: number | null; prev30: number | null; n7: number; n30: number;
  series: { date: string; value: number | null }[];
};
type QualityApi = { api: string; name: string; open: boolean; calls7: number; calls30: number; errorRate30: number | null; p50: number | null; p95: number | null; trips30: number };
const QUALITY_GROUPS: { key: QualityMetric['group']; title: string; description: string }[] = [
  { key: 'location', title: 'Location', description: 'How precisely shoppers’ delivery points are found and confirmed.' },
  { key: 'search', title: 'Search', description: 'Delivery-address search: do people find the place?' },
  { key: 'routes', title: 'Routes and ETA', description: 'Predicted vs actual arrival, re-routes, and in-app navigation.' },
  { key: 'reliability', title: 'Google reliability', description: 'Errors, latency and circuit-breaker trips across the Maps APIs.' },
];

const fmtQ = (v: number | null, unit: string) => (v == null ? '—' : unit === '%' ? `${v.toFixed(1)}%` : unit === 'ms' ? `${fmtNum(Math.round(v))} ms` : `${Number.isInteger(v) ? fmtNum(v) : v.toFixed(1)}${unit ? ` ${unit}` : ''}`);

function Trend({ now, before, better, unit }: { now: number | null; before: number | null; better: 'up' | 'down'; unit: string }) {
  if (now == null || before == null) return <span className="text-xs text-muted">no earlier data</span>;
  const diff = now - before;
  if (Math.abs(diff) < 0.05) return <span className="text-xs text-muted">no change</span>;
  const good = better === 'up' ? diff > 0 : diff < 0;
  return (
    <span className={cn('text-xs font-semibold tabular', good ? 'text-success' : 'text-danger')} data-trend={good ? 'good' : 'bad'}>
      {diff > 0 ? '▲' : '▼'} {fmtQ(Math.abs(diff), unit === '%' ? ' pts' : unit).replace('%', '')}
    </span>
  );
}

function MapsQuality({ d }: { d: { metrics: QualityMetric[]; apis: QualityApi[]; zeroResultQueries: { q: string; count: number }[] } }) {
  return (
    <div className="grid gap-6" data-maps-quality>
      {QUALITY_GROUPS.map((g) => {
        const ms = d.metrics.filter((m) => m.group === g.key);
        return (
          <section key={g.key} aria-labelledby={`mq-${g.key}`}>
            <div className="mb-3">
              <h2 id={`mq-${g.key}`} className="font-display text-xl">{g.title}</h2>
              <p className="text-[13px] text-muted">{g.description}</p>
            </div>
            <div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-3">
              {ms.map((m, i) => (
                <Rise key={m.key} i={i}>
                  <Card className="h-full p-4" data-metric={m.key}>
                    <div className="flex items-start justify-between gap-3">
                      <div className="min-w-0">
                        <div className="text-[13px] font-semibold">{m.label}</div>
                        {m.hint && <div className="mt-0.5 text-xs text-muted">{m.hint}</div>}
                      </div>
                      <Spark series={m.series} />
                    </div>
                    <div className="mt-3 grid grid-cols-2 gap-3">
                      <div>
                        <div className="t-label text-muted">7 days</div>
                        <div className="font-display text-2xl tabular">{fmtQ(m.d7, m.unit)}</div>
                        <Trend now={m.d7} before={m.prev7} better={m.better} unit={m.unit} />
                      </div>
                      <div>
                        <div className="t-label text-muted">30 days</div>
                        <div className="font-display text-2xl tabular">{fmtQ(m.d30, m.unit)}</div>
                        <Trend now={m.d30} before={m.prev30} better={m.better} unit={m.unit} />
                      </div>
                    </div>
                    <div className="mt-2 text-[11.5px] text-muted tabular">{m.group === 'reliability' ? 'From the API’s own counters' : `${fmtNum(m.n7)} in 7 days · ${fmtNum(m.n30)} in 30`}</div>
                  </Card>
                </Rise>
              ))}
            </div>
          </section>
        );
      })}
      <div className="grid gap-4 lg:grid-cols-[1fr_380px]">
        <Card className="overflow-hidden">
          <CardHeader title="By Google API (30 days)" description="An open breaker means the simulation is standing in for that API right now." />
          {d.apis.length === 0 ? <EmptyState title="No Google calls yet" body="With the simulation provider nothing is called or billed." /> : (
            <div className="overflow-x-auto">
              <table className="w-full text-sm">
                <thead><tr className="text-left text-xs text-muted">{['API', 'Calls (7d)', 'Calls (30d)', 'Errors', 'P50', 'P95', 'Trips'].map((h) => <th key={h} className="px-5 py-2 font-semibold">{h}</th>)}</tr></thead>
                <tbody className="divide-y divide-hairline">
                  {d.apis.map((a) => (
                    <tr key={a.api} data-api={a.api}>
                      <td className="px-5 py-2.5 font-semibold">{a.name}{a.open && <span className="ml-2 rounded-full bg-danger/10 px-2 py-0.5 text-[11px] font-semibold text-danger">Paused</span>}</td>
                      <td className="px-5 py-2.5 tabular">{fmtNum(a.calls7)}</td>
                      <td className="px-5 py-2.5 tabular">{fmtNum(a.calls30)}</td>
                      <td className="px-5 py-2.5 tabular">{fmtQ(a.errorRate30, '%')}</td>
                      <td className="px-5 py-2.5 tabular">{fmtQ(a.p50, 'ms')}</td>
                      <td className="px-5 py-2.5 tabular">{fmtQ(a.p95, 'ms')}</td>
                      <td className="px-5 py-2.5 tabular">{fmtNum(a.trips30)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </Card>
        <Card className="overflow-hidden">
          <CardHeader title="Addresses not found (30 days)" description="Landmarks and informal places shoppers typed that returned nothing." />
          {d.zeroResultQueries.length === 0 ? <EmptyState icon={<MapPin />} title="Every address search found something" /> : (
            <ul className="divide-y divide-hairline">
              {d.zeroResultQueries.map((z) => (
                <li key={z.q} className="flex items-center justify-between gap-3 px-5 py-2.5 text-sm"><span className="truncate">{z.q}</span><span className="text-xs text-muted tabular">{fmtNum(z.count)}×</span></li>
              ))}
            </ul>
          )}
        </Card>
      </div>
    </div>
  );
}

function Spark({ series }: { series: { date: string; value: number | null }[] }) {
  if (!series.some((p) => p.value != null)) return <div className="h-9 w-24" aria-hidden />;
  return (
    <div className="h-9 w-24 shrink-0" aria-hidden>
      <ResponsiveContainer>
        <AreaChart data={series} margin={{ top: 2, right: 0, left: 0, bottom: 2 }}>
          <Area dataKey="value" type="monotone" stroke="var(--sw-accent)" strokeWidth={1.5} fill="var(--sw-accent)" fillOpacity={0.12} connectNulls isAnimationActive={false} />
        </AreaChart>
      </ResponsiveContainer>
    </div>
  );
}
