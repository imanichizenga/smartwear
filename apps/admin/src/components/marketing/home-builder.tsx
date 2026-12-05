'use client';

import { useState } from 'react';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { DndContext, KeyboardSensor, PointerSensor, closestCenter, useSensor, useSensors, type DragEndEvent } from '@dnd-kit/core';
import { SortableContext, arrayMove, sortableKeyboardCoordinates, useSortable, verticalListSortingStrategy } from '@dnd-kit/sortable';
import { CSS } from '@dnd-kit/utilities';
import { AnimatePresence, motion } from 'motion/react';
import {
  CalendarClock, ChevronDown, CircleDot, Clock, Eye, EyeOff, GalleryHorizontal, GripVertical, Heart, History, Image as ImageIcon, LayoutGrid, Plus, Rows3, Shapes, Sparkles, Store, Tag, Trash2, Users, Wand2,
  AtSign, type LucideIcon } from 'lucide-react';
import { toast } from 'sonner';
import { LoaderA } from '@/components/brand/LoaderA';
import { ActionButton, Button } from '@/components/ui/button';
import { Dialog } from '@/components/ui/dialog';
import { Field, Input, Select } from '@/components/ui/field';
import { fromLocalInput, RowsSkeleton, toLocalInput } from '@/components/ui/kit';
import { MediaImage } from '@/components/ui/media-image';
import { ProductPicker } from '@/components/ui/pickers';
import { SOURCE_RING, SourceBadge, SourceRing } from '@/components/ui/source-badge';
import { Card, Chip, PageHeader, Switch } from '@/components/ui/primitives';
import { api, ApiError } from '@/lib/api';
import { useBrands, useCategories, useCollections, type ProductRow } from '@/lib/catalog';
import { cn } from '@/lib/cn';
import { fmtDateTime, fmtMoney } from '@/lib/format';
import { useNow } from '@/lib/use-now';
import type { MediaOut } from '@/lib/types';
import { BrandName } from '@/components/brand/BrandMark';

interface Section { id: string; type: string; title: string; titleSw: string | null; subtitle: string | null; config: Record<string, unknown>; sortOrder: number; isActive: boolean; startsAt: string | null; endsAt: string | null; segment: { customerTypes?: string[]; departments?: string[]; signedIn?: boolean } }
interface MenuGroup { label?: string; labelSw?: string; categoryIds: string[] }
const MENU_LINKS = [['new_in', 'New in'], ['sale', 'Sale'], ['all_categories', 'All categories']] as const;
const DEPARTMENTS = ['women', 'men', 'kids'];

/**
 * The header menu's groups (split by thin dividers in the app): drag a category onto another group — or click it to
 * move it to the next group — and toggle the quick links shown last. Defaults mirror the API: departments, then
 * the other categories.
 */
function MenuGroupsEditor({ cfg, setCfg, cats }: { cfg: Record<string, unknown>; setCfg: (c: Record<string, unknown>) => void; cats: { id: string; name: string }[] }) {
  const [over, setOver] = useState<number | null>(null);
  const saved = cfg.menuGroups as MenuGroup[] | undefined;
  const groups: MenuGroup[] = saved?.length
    ? saved
    : [
        { categoryIds: DEPARTMENTS.map((d) => cats.find((c) => c.name.toLowerCase() === d)?.id).filter((x): x is string => !!x) },
        { categoryIds: cats.filter((c) => !DEPARTMENTS.includes(c.name.toLowerCase())).map((c) => c.id) },
      ];
  const placed = new Set(groups.flatMap((g) => g.categoryIds));
  // Categories nobody placed land in the last group (the API does the same), so nothing silently disappears.
  const shown = groups.map((g, i) => (i === groups.length - 1 ? { ...g, categoryIds: [...g.categoryIds, ...cats.filter((c) => !placed.has(c.id)).map((c) => c.id)] } : g));
  const name = (id: string) => cats.find((c) => c.id === id)?.name;
  const save = (next: MenuGroup[]) => setCfg({ menuGroups: next });
  const move = (id: string, to: number) => save(shown.map((g, i) => ({ ...g, categoryIds: i === to ? [...g.categoryIds.filter((x) => x !== id), id] : g.categoryIds.filter((x) => x !== id) })));
  const links = (cfg.menuLinks as string[] | undefined) ?? MENU_LINKS.map(([k]) => k);
  return (
    <Field label="Menu groups" help="Groups appear top to bottom, split by thin dividers. Drag a category to another group (or click it to move it down a group).">
      {() => (
        <div className="grid gap-2">
          {shown.map((g, gi) => (
            <div
              key={gi}
              onDragOver={(e) => { e.preventDefault(); setOver(gi); }}
              onDragLeave={() => setOver(null)}
              onDrop={(e) => { e.preventDefault(); setOver(null); const id = e.dataTransfer.getData('text/plain'); if (id) move(id, gi); }}
              className={cn('grid gap-2 rounded-sm border p-2.5', over === gi ? 'border-ink bg-blush/40' : 'border-hairline')}
            >
              <div className="flex items-center gap-2">
                <span className="text-[11px] font-semibold uppercase tracking-[0.08em] text-muted">Group {gi + 1}</span>
                <Input aria-label={`Group ${gi + 1} label`} placeholder="Label (optional)" value={g.label ?? ''} onChange={(e) => save(shown.map((x, i) => (i === gi ? { ...x, label: e.target.value || undefined } : x)))} className="h-8 max-w-48 text-[13px]" />
                <Input aria-label={`Group ${gi + 1} Swahili label`} placeholder="Swahili label" value={g.labelSw ?? ''} onChange={(e) => save(shown.map((x, i) => (i === gi ? { ...x, labelSw: e.target.value || undefined } : x)))} className="h-8 max-w-48 text-[13px]" />
                {shown.length > 1 && g.categoryIds.length === 0 && <button type="button" onClick={() => save(shown.filter((_, i) => i !== gi))} className="ml-auto text-[12px] text-muted underline">Remove</button>}
              </div>
              <div className="flex min-h-8 flex-wrap gap-1.5">
                {g.categoryIds.map((id) => name(id) && (
                  <button key={id} type="button" draggable onDragStart={(e) => e.dataTransfer.setData('text/plain', id)} onClick={() => move(id, (gi + 1) % shown.length)} className="inline-flex h-8 cursor-grab items-center gap-1.5 rounded-full border border-hairline bg-surface px-3 text-[13px]">
                    <GripVertical className="size-3 text-muted" strokeWidth={1.5} />{name(id)}
                  </button>
                ))}
                {g.categoryIds.length === 0 && <span className="self-center text-[12px] text-muted">Drop categories here</span>}
              </div>
            </div>
          ))}
          <div className="flex flex-wrap items-center gap-1.5">
            <Button size="sm" variant="ghost" onClick={() => save([...shown, { categoryIds: [] }])}><Plus className="size-3.5" strokeWidth={1.5} /> Add group</Button>
            <span className="ml-2 text-[12px] text-muted">Quick links (last group):</span>
            {MENU_LINKS.map(([k, label]) => <button key={k} type="button" onClick={() => setCfg({ menuLinks: links.includes(k) ? links.filter((x) => x !== k) : MENU_LINKS.map(([x]) => x).filter((x) => x === k || links.includes(x)) })} className={cn('h-8 rounded-full border px-3 text-[13px]', links.includes(k) ? 'border-ink bg-ink text-on-ink' : 'border-hairline bg-surface')}>{label}</button>)}
          </div>
        </div>
      )}
    </Field>
  );
}

interface BannerLite { id: string; title: string; media: MediaOut; isActive: boolean }

const ICON: Record<string, LucideIcon> = { category_bar: Shapes, stories: CircleDot, hero: GalleryHorizontal, new_in: Sparkles, collections: LayoutGrid, for_you: Heart, brand_spotlight: Tag, beauty_corner: Wand2, recently_viewed: History, drop_countdown: CalendarClock, category_tiles: Rows3, product_rail: Store, banner: ImageIcon, looks_teaser: ImageIcon, posts: AtSign };

export function HomeBuilder() {
  const qc = useQueryClient();
  const q = useQuery({ queryKey: ['home-sections'], queryFn: () => api<{ items: Section[]; types: { key: string; label: string }[] }>('/admin/home/sections') });
  const [order, setOrder] = useState<string[] | null>(null);
  const [edit, setEdit] = useState<Partial<Section> | null>(null);
  const [seg, setSeg] = useState({ customerType: 'RETAIL', signedIn: true, locale: 'en' });
  const sensors = useSensors(useSensor(PointerSensor, { activationConstraint: { distance: 5 } }), useSensor(KeyboardSensor, { coordinateGetter: sortableKeyboardCoordinates }));
  const items = q.data?.items ?? [];
  const byId = new Map(items.map((s) => [s.id, s]));
  const ordered = (order ?? items.map((s) => s.id)).map((id) => byId.get(id)).filter(Boolean) as Section[];
  const types = q.data?.types ?? [];
  const label = (t: string) => types.find((x) => x.key === t)?.label ?? t;
  const refresh = () => { void qc.invalidateQueries({ queryKey: ['home-sections'] }); void qc.invalidateQueries({ queryKey: ['home-preview'] }); };

  const onSort = async ({ active, over }: DragEndEvent) => {
    if (!over || active.id === over.id) return;
    const ids = ordered.map((s) => s.id);
    const next = arrayMove(ids, ids.indexOf(String(active.id)), ids.indexOf(String(over.id)));
    setOrder(next);
    try {
      await api('/admin/home/sections/reorder', { body: { ids: next } });
      void qc.invalidateQueries({ queryKey: ['home-preview'] });
    } catch {
      toast.error('Could not reorder');
      setOrder(null);
    }
  };
  const toggle = async (s: Section) => {
    await api(`/admin/home/sections/${s.id}`, { method: 'PATCH', body: { isActive: !s.isActive } });
    refresh();
  };
  const save = async () => {
    if (!edit) return;
    const body = { type: edit.type, title: edit.title ?? '', titleSw: edit.titleSw ?? '', subtitle: edit.subtitle ?? '', config: edit.config ?? {}, isActive: edit.isActive ?? true, startsAt: edit.startsAt ?? null, endsAt: edit.endsAt ?? null, segment: edit.segment ?? {} };
    try {
      await api(edit.id ? `/admin/home/sections/${edit.id}` : '/admin/home/sections', { method: edit.id ? 'PATCH' : 'POST', body });
      toast.success('Section saved');
      setEdit(null);
      setOrder(null);
      refresh();
    } catch (e) {
      toast.error(e instanceof ApiError ? e.message : 'Could not save');
    }
  };

  return (
    <>
      <PageHeader title="Home layout" description="The app’s Home screen is exactly this list, top to bottom. Drag to reorder, schedule a section, or show it only to a segment."
        actions={<Button icon={<Plus strokeWidth={1.5} />} onClick={() => setEdit({ type: 'product_rail', isActive: true, config: { limit: 10 }, segment: {} })}>Add section</Button>} />
      <div className="grid gap-6 lg:grid-cols-[minmax(0,1fr)_340px]">
        <Card className="overflow-hidden">
          {q.isPending ? <RowsSkeleton rows={6} /> : (
            <DndContext sensors={sensors} collisionDetection={closestCenter} onDragEnd={(e) => void onSort(e)}>
              <SortableContext items={ordered.map((s) => s.id)} strategy={verticalListSortingStrategy}>
                <ul className="divide-y divide-hairline">
                  {ordered.map((s, i) => <Row key={s.id} s={s} i={i} label={label(s.type)} onEdit={() => setEdit(s)} onToggle={() => void toggle(s)} />)}
                </ul>
              </SortableContext>
            </DndContext>
          )}
        </Card>
        <div className="lg:sticky lg:top-6 lg:self-start">
          <div className="mb-3 flex items-center justify-center gap-2 text-[12px]">
            <Select value={seg.customerType} onChange={(e) => setSeg({ ...seg, customerType: e.target.value })} className="w-28" aria-label="Preview as"><option value="RETAIL">Retail</option><option value="WHOLESALE">Wholesale</option></Select>
            <Select value={seg.signedIn ? '1' : '0'} onChange={(e) => setSeg({ ...seg, signedIn: e.target.value === '1' })} className="w-28" aria-label="Signed in"><option value="1">Signed in</option><option value="0">Guest</option></Select>
            <Select value={seg.locale} onChange={(e) => setSeg({ ...seg, locale: e.target.value })} className="w-20" aria-label="Language"><option value="en">EN</option><option value="sw">SW</option></Select>
          </div>
          <HomePreview seg={seg} />
        </div>
      </div>
      <SectionDialog edit={edit} setEdit={setEdit} types={types} onSave={save} onDelete={async () => { if (!edit?.id) return; await api(`/admin/home/sections/${edit.id}`, { method: 'DELETE' }); setEdit(null); setOrder(null); refresh(); }} />
    </>
  );
}

function Row({ s, i, label, onEdit, onToggle }: { s: Section; i: number; label: string; onEdit: () => void; onToggle: () => void }) {
  const { attributes, listeners, setNodeRef, transform, transition, isDragging } = useSortable({ id: s.id });
  const Icon = ICON[s.type] ?? Rows3;
  const now = useNow(60_000);
  const scheduled = (s.startsAt && new Date(s.startsAt).getTime() > now) || (s.endsAt && new Date(s.endsAt).getTime() < now);
  const segs = [...(s.segment.customerTypes ?? []).map((t) => (t === 'WHOLESALE' ? 'Wholesale' : 'Retail')), ...(s.segment.departments ?? []), ...(s.segment.signedIn === true ? ['Signed in'] : s.segment.signedIn === false ? ['Guests'] : [])];
  return (
    <motion.li ref={setNodeRef} style={{ transform: CSS.Transform.toString(transform), transition }} initial={{ opacity: 0, y: 6 }} animate={{ opacity: 1, y: 0 }} transition={{ delay: Math.min(i, 12) * 0.02 }}
      className={cn('flex items-center gap-3 bg-surface px-3 py-3 sm:px-4', isDragging && 'relative z-10 shadow-floating', !s.isActive && 'opacity-55')}>
      <button type="button" {...attributes} {...listeners} aria-label={`Drag ${label}`} className="flex size-8 cursor-grab items-center justify-center rounded-xs text-muted hover:bg-ink/5 active:cursor-grabbing"><GripVertical className="size-4" strokeWidth={1.5} /></button>
      <span className="flex size-9 shrink-0 items-center justify-center rounded-full bg-accent-soft"><Icon className="size-4" strokeWidth={1.5} /></span>
      <button type="button" onClick={onEdit} className="min-w-0 flex-1 text-left">
        <div className="truncate text-sm font-semibold">{s.title || label}</div>
        <div className="flex flex-wrap items-center gap-1.5 text-xs text-muted">
          {s.title && s.title !== label && <span>{label}</span>}
          {!s.title && <span>{s.isActive ? 'Always shown' : 'Hidden'}</span>}
          {scheduled && <span className="inline-flex items-center gap-1 text-warning"><Clock className="size-3" strokeWidth={1.75} />{s.startsAt && new Date(s.startsAt).getTime() > now ? `from ${fmtDateTime(s.startsAt)}` : 'ended'}</span>}
          {segs.length > 0 && <span className="inline-flex items-center gap-1"><Users className="size-3" strokeWidth={1.75} />{segs.join(', ')}</span>}
        </div>
      </button>
      <Button size="icon-sm" variant="ghost" onClick={onToggle} aria-label={s.isActive ? 'Hide section' : 'Show section'}>{s.isActive ? <Eye strokeWidth={1.5} /> : <EyeOff strokeWidth={1.5} />}</Button>
    </motion.li>
  );
}

function SectionDialog({ edit, setEdit, types, onSave, onDelete }: { edit: Partial<Section> | null; setEdit: (s: Partial<Section> | null) => void; types: { key: string; label: string }[]; onSave: () => Promise<void>; onDelete: () => Promise<void> }) {
  const cols = useCollections();
  const brands = useBrands();
  const cats = useCategories();
  const banners = useQuery({ queryKey: ['banners'], enabled: !!edit, queryFn: async () => (await api<{ items: BannerLite[] }>('/admin/banners')).items });
  const [prodTitles, setProdTitles] = useState<{ id: string; title: string }[] | null>(null);
  const cfg = (edit?.config ?? {}) as Record<string, unknown>;
  const setCfg = (p: Record<string, unknown>) => edit && setEdit({ ...edit, config: { ...cfg, ...p } });
  const segment = edit?.segment ?? {};
  const setSeg = (p: Partial<Section['segment']>) => edit && setEdit({ ...edit, segment: { ...segment, ...p } });
  const ids = (k: string) => (cfg[k] as string[] | undefined) ?? [];
  const toggleId = (k: string, id: string) => setCfg({ [k]: ids(k).includes(id) ? ids(k).filter((x) => x !== id) : [...ids(k), id] });
  const productIds = ids('productIds');
  const titles = useQuery({
    queryKey: ['section-products', edit?.id],
    enabled: !!edit?.id && productIds.length > 0,
    queryFn: async () => (await api<{ items: ProductRow[] }>('/admin/products', { query: { ids: productIds.join(','), limit: 200 } })).items.map((p) => ({ id: p.id, title: p.title })),
  });
  const pickerValue = prodTitles ?? titles.data ?? [];
  const t = edit?.type;
  return (
    <Dialog open={!!edit} onOpenChange={(v) => { if (!v) { setEdit(null); setProdTitles(null); } }} size="lg" title={edit?.id ? 'Edit section' : 'New section'}
      footer={<>{edit?.id && <ActionButton variant="danger" className="mr-auto" icon={<Trash2 strokeWidth={1.5} />} onAction={onDelete}>Delete</ActionButton>}<Button variant="ghost" onClick={() => setEdit(null)}>Cancel</Button><ActionButton onAction={onSave}>Save</ActionButton></>}>
      {edit && (
        <div className="grid gap-5">
          <div className="grid gap-4 sm:grid-cols-2">
            <Field label="Type">{(id) => <Select id={id} value={edit.type} disabled={!!edit.id} onChange={(e) => setEdit({ ...edit, type: e.target.value, config: {} })}>{types.map((x) => <option key={x.key} value={x.key}>{x.label}</option>)}</Select>}</Field>
            <label className="flex items-end gap-2 pb-2 text-[13px]"><Switch checked={edit.isActive ?? true} onCheckedChange={(v) => setEdit({ ...edit, isActive: v })} label="Visible" /> Visible</label>
            {t !== 'stories' && t !== 'hero' && t !== 'banner' && t !== 'category_bar' && (
              <>
                <Field label="Title" optional>{(id) => <Input id={id} value={edit.title ?? ''} onChange={(e) => setEdit({ ...edit, title: e.target.value })} placeholder="Wedding guest edit" />}</Field>
                <Field label="Swahili title" optional>{(id) => <Input id={id} value={edit.titleSw ?? ''} onChange={(e) => setEdit({ ...edit, titleSw: e.target.value })} />}</Field>
                <Field label="Subtitle" optional className="sm:col-span-2">{(id) => <Input id={id} value={edit.subtitle ?? ''} onChange={(e) => setEdit({ ...edit, subtitle: e.target.value })} />}</Field>
              </>
            )}
          </div>

          <div className="grid gap-4 rounded-sm bg-canvas p-4">
            <div className="label-caps text-muted">Content</div>
            {(t === 'hero' || t === 'banner') && (
              <div className="grid grid-cols-3 gap-2 sm:grid-cols-4">
                {(banners.data ?? []).map((b) => {
                  const on = t === 'hero' ? ids('bannerIds').includes(b.id) : cfg.bannerId === b.id;
                  return (
                    <button key={b.id} type="button" onClick={() => (t === 'hero' ? toggleId('bannerIds', b.id) : setCfg({ bannerId: b.id }))} className={cn('relative overflow-hidden rounded-xs text-left outline-offset-2', on && 'outline-2 outline-ink')}>
                      <MediaImage media={b.media} ratio="4 / 5" sizes="120px" rounded="xs" />
                      <span className="absolute inset-x-0 bottom-0 truncate bg-gradient-to-t from-black/70 p-1.5 text-[11px] text-white">{b.title}</span>
                    </button>
                  );
                })}
              </div>
            )}
            {t === 'hero' && <Field label="Auto-advance (seconds)">{(id) => <Input id={id} inputMode="numeric" value={Number(cfg.autoAdvanceMs ?? 5500) / 1000} onChange={(e) => setCfg({ autoAdvanceMs: Math.max(2, Number(e.target.value) || 5.5) * 1000 })} className="w-32" />}</Field>}
            {t === 'collections' && (
              <div className="flex flex-wrap gap-1.5">{cols.data?.map((c) => <button key={c.id} type="button" onClick={() => toggleId('collectionIds', c.id)} className={cn('h-8 rounded-sm border px-2.5 text-[13px]', ids('collectionIds').includes(c.id) ? 'border-ink bg-ink text-on-ink' : 'border-hairline bg-surface')}>{c.title}</button>)}</div>
            )}
            {t === 'drop_countdown' && <Field label="Drop">{(id) => <Select id={id} value={(cfg.collectionId as string) ?? ''} onChange={(e) => setCfg({ collectionId: e.target.value || undefined })}><option value="">Next upcoming drop</option>{cols.data?.filter((c) => c.isDrop).map((c) => <option key={c.id} value={c.id}>{c.title}</option>)}</Select>}</Field>}
            {t === 'brand_spotlight' && <Field label="Brand">{(id) => <Select id={id} value={(cfg.brandId as string) ?? ''} onChange={(e) => setCfg({ brandId: e.target.value || undefined })}><option value="">Rotate featured brands</option>{brands.data?.map((b) => <option key={b.id} value={b.id}>{b.name}</option>)}</Select>}</Field>}
            {t === 'category_bar' && (
              <div className="grid gap-4">
                <div className="grid gap-4 sm:grid-cols-2">
                  <Field label="Style" help="Menu: categories open from the hanger button in the Home header (no row under it). Chips or circles bring the row back; the header button stays.">{(id) => <Select id={id} value={(cfg.style as string) ?? 'menu'} onChange={(e) => setCfg({ style: e.target.value })}><option value="menu">Menu (in header) — recommended</option><option value="chips">Chips — compact rounded pills under the header</option><option value="circles">Circles — small photos with a caption</option></Select>}</Field>
                  <div className="grid gap-2 self-end pb-1 text-[13px]">
                    {cfg.style !== undefined && cfg.style !== 'menu' && <label className="flex items-center gap-2"><Switch checked={cfg.showAll !== false} onCheckedChange={(v) => setCfg({ showAll: v })} label="Show All first" /> Start with “All”</label>}
                    <label className="flex items-center gap-2"><Switch checked={!!cfg.showEmpty} onCheckedChange={(v) => setCfg({ showEmpty: v })} label="Show empty categories" /> Show categories with no products yet</label>
                    {cfg.style === 'circles' && <label className="flex items-center gap-2"><Switch checked={!!cfg.showLabel} onCheckedChange={(v) => setCfg({ showLabel: v })} label="Show label" /> Show the small “Categories” label</label>}
                  </div>
                </div>
                <Field label="Categories, in order" optional help="Tap in the order they should appear. Leave empty to show every top-level category in its usual order.">
                  {() => (
                    <div className="flex max-h-48 flex-wrap gap-1.5 overflow-y-auto">
                      {cats.data?.filter((c) => c.depth <= 1).map((c) => {
                        const at = ids('categoryIds').indexOf(c.id);
                        return (
                          <button key={c.id} type="button" onClick={() => toggleId('categoryIds', c.id)} className={cn('inline-flex h-8 items-center gap-1.5 rounded-full border px-3 text-[13px]', at >= 0 ? 'border-ink bg-ink text-on-ink' : 'border-hairline bg-surface')}>
                            {at >= 0 && <span className="flex size-4 items-center justify-center rounded-full bg-on-ink text-[10px] font-semibold text-ink tabular">{at + 1}</span>}
                            {c.label}
                          </button>
                        );
                      })}
                    </div>
                  )}
                </Field>
                {(cfg.style ?? 'menu') === 'menu' && <MenuGroupsEditor cfg={cfg} setCfg={setCfg} cats={(cats.data ?? []).filter((c) => (ids('categoryIds').length ? ids('categoryIds').includes(c.id) : c.depth === 0))} />}
                <Field label="Quick filters in the drawer" help="Shortcuts shown above the subcategories when a shopper opens a category.">
                  {() => {
                    const all = [['new_in', 'New in'], ['best_sellers', 'Best sellers'], ['sale', 'Sale']] as const;
                    const on = (cfg.quickFilters as string[] | undefined) ?? all.map(([k]) => k);
                    return (
                      <div className="flex flex-wrap gap-1.5">
                        {all.map(([k, label]) => <button key={k} type="button" onClick={() => setCfg({ quickFilters: on.includes(k) ? on.filter((x) => x !== k) : all.map(([x]) => x).filter((x) => x === k || on.includes(x)) })} className={cn('h-8 rounded-full border px-3 text-[13px]', on.includes(k) ? 'border-ink bg-ink text-on-ink' : 'border-hairline bg-surface')}>{label}</button>)}
                      </div>
                    );
                  }}
                </Field>
              </div>
            )}
            {t === 'category_tiles' && (
              <div className="flex max-h-48 flex-wrap gap-1.5 overflow-y-auto">{cats.data?.filter((c) => c.depth <= 1).map((c) => <button key={c.id} type="button" onClick={() => toggleId('categoryIds', c.id)} className={cn('h-8 rounded-sm border px-2.5 text-[13px]', ids('categoryIds').includes(c.id) ? 'border-ink bg-ink text-on-ink' : 'border-hairline bg-surface')}>{c.label}</button>)}</div>
            )}
            {t === 'posts' && (
              <div className="grid gap-3">
                <p className="text-[13px] text-muted">Instagram and Facebook posts (photos, carousels and albums), newest first. No heading in the app: each card carries its source’s colours (pink–orange for Instagram, blue for Facebook). Hidden until there are posts — connect a source in Settings.</p>
                <label className="flex items-center gap-2 text-[13px]"><Switch checked={cfg.showCaption !== false} onCheckedChange={(v) => setCfg({ showCaption: v })} label="Show captions" /> Show captions under the cards</label>
              </div>
            )}
            {t === 'stories' && (
              <div className="grid gap-3 sm:grid-cols-2">
                <label className="flex items-center gap-2 text-[13px]"><Switch checked={cfg.showSocial !== false} onCheckedChange={(v) => setCfg({ showSocial: v })} label="Show social stories" /> Show Instagram stories &amp; WhatsApp status</label>
                <Field label="Order">{(id) => <Select id={id} value={(cfg.order as string) ?? 'social_first'} onChange={(e) => setCfg({ order: e.target.value })}><option value="social_first">Social first (unseen first)</option><option value="editorial_first">Editorial first (unseen first)</option></Select>}</Field>
              </div>
            )}
            {t === 'new_in' && <Field label="Published in the last (days)">{(id) => <Input id={id} inputMode="numeric" value={Number(cfg.days ?? 30)} onChange={(e) => setCfg({ days: Number(e.target.value) || 30 })} className="w-32" />}</Field>}
            {(t === 'beauty_corner' || t === 'product_rail') && <Field label="Category" optional>{(id) => <Select id={id} value={(cfg.categoryId as string) ?? ''} onChange={(e) => setCfg({ categoryId: e.target.value || undefined })}><option value="">{t === 'beauty_corner' ? 'All beauty' : 'Any'}</option>{cats.data?.map((c) => <option key={c.id} value={c.id}>{c.label}</option>)}</Select>}</Field>}
            {t === 'product_rail' && (
              <>
                <Field label="Hand-pick products" optional help="Leave empty to fill from the category, collection or tag.">{() => <ProductPicker value={pickerValue} onChange={(v) => { setProdTitles(v); setCfg({ productIds: v.map((x) => x.id) }); }} />}</Field>
                <div className="grid gap-4 sm:grid-cols-3">
                  <Field label="Collection" optional>{(id) => <Select id={id} value={(cfg.collectionId as string) ?? ''} onChange={(e) => setCfg({ collectionId: e.target.value || undefined })}><option value="">—</option>{cols.data?.map((c) => <option key={c.id} value={c.id}>{c.title}</option>)}</Select>}</Field>
                  <Field label="Tag" optional>{(id) => <Input id={id} value={(cfg.tag as string) ?? ''} onChange={(e) => setCfg({ tag: e.target.value.toLowerCase() || undefined })} />}</Field>
                  <Field label="Sort">{(id) => <Select id={id} value={(cfg.sort as string) ?? 'popular'} onChange={(e) => setCfg({ sort: e.target.value })}><option value="popular">Most popular</option><option value="newest">Newest</option><option value="price_asc">Price ↑</option></Select>}</Field>
                </div>
              </>
            )}
            {!['hero', 'banner', 'drop_countdown', 'brand_spotlight', 'category_tiles', 'category_bar', 'collections'].includes(t ?? '') && (
              <Field label="How many items">{(id) => <Input id={id} inputMode="numeric" value={Number(cfg.limit ?? 10)} onChange={(e) => setCfg({ limit: Math.min(30, Number(e.target.value) || 10) })} className="w-32" />}</Field>
            )}
          </div>

          <div className="grid gap-4 sm:grid-cols-2">
            <Field label="Show from" optional>{(id) => <Input id={id} type="datetime-local" value={toLocalInput(edit.startsAt)} onChange={(e) => setEdit({ ...edit, startsAt: fromLocalInput(e.target.value) })} />}</Field>
            <Field label="Until" optional>{(id) => <Input id={id} type="datetime-local" value={toLocalInput(edit.endsAt)} onChange={(e) => setEdit({ ...edit, endsAt: fromLocalInput(e.target.value) })} />}</Field>
          </div>
          <Field label="Audience" help="Leave everything off to show it to everyone.">
            {() => (
              <div className="flex flex-wrap gap-1.5">
                {(['RETAIL', 'WHOLESALE'] as const).map((ct) => {
                  const on = segment.customerTypes?.includes(ct);
                  return <button key={ct} type="button" onClick={() => setSeg({ customerTypes: on ? (segment.customerTypes ?? []).filter((x) => x !== ct) : [...(segment.customerTypes ?? []), ct] })} className={cn('h-8 rounded-sm border px-2.5 text-[13px]', on ? 'border-ink bg-ink text-on-ink' : 'border-hairline')}>{ct === 'RETAIL' ? 'Retail' : 'Wholesale'}</button>;
                })}
                <span className="mx-1 w-px bg-hairline" />
                {['women', 'men', 'kids'].map((d) => {
                  const on = segment.departments?.includes(d);
                  return <button key={d} type="button" onClick={() => setSeg({ departments: on ? (segment.departments ?? []).filter((x) => x !== d) : [...(segment.departments ?? []), d] })} className={cn('h-8 rounded-sm border px-2.5 text-[13px] capitalize', on ? 'border-ink bg-ink text-on-ink' : 'border-hairline')}>{d}</button>;
                })}
                <span className="mx-1 w-px bg-hairline" />
                <Select value={segment.signedIn === undefined ? '' : segment.signedIn ? '1' : '0'} onChange={(e) => setSeg({ signedIn: e.target.value === '' ? undefined : e.target.value === '1' })} className="w-36" aria-label="Signed in"><option value="">Guests & members</option><option value="1">Signed in only</option><option value="0">Guests only</option></Select>
              </div>
            )}
          </Field>
        </div>
      )}
    </Dialog>
  );
}

/* ------------------------------------------------------------ phone preview (server-rendered feed) */
interface Card_ { id: string; title: string; brand: { name: string } | null; cover: MediaOut | null; price: { yourPrice: number; currency: string } | null }
interface PreviewSection { style?: string; id: string; type: string; title: string | null; subtitle: string | null; items?: (Card_ & { media?: MediaOut; name?: string; caption?: string; ctaLabel?: string; eyebrow?: string; hasChildren?: boolean; source?: 'editorial' | 'instagram' | 'whatsapp'; slides?: MediaOut[]; slideCount?: number })[]; drop?: { title: string; subtitle: string | null; launchesAt: string | null; cover: MediaOut | null }; brand?: { name: string; story: string | null; cover: MediaOut | null } }

function HomePreview({ seg }: { seg: { customerType: string; signedIn: boolean; locale: string } }) {
  const q = useQuery({ queryKey: ['home-preview', seg], queryFn: () => api<{ sections: PreviewSection[] }>('/admin/home/preview', { body: seg }) });
  return (
    <div className="relative mx-auto h-[640px] w-[316px] overflow-hidden rounded-[42px] border-[7px] border-black bg-canvas shadow-floating">
      <div className="absolute left-1/2 top-2 z-20 h-5 w-24 -translate-x-1/2 rounded-full bg-black" />
      {q.isFetching && <div className="absolute inset-x-0 top-9 z-20 flex justify-center"><LoaderA size="sm" /></div>}
      <div className="scrollbar-none h-full overflow-y-auto pb-10 pt-10">
        <div className="px-4 pb-2 font-display text-[26px] leading-8"><BrandName /></div>
        <AnimatePresence initial={false}>
          {(q.data?.sections ?? []).map((s) => (
            <motion.div key={s.id} layout initial={{ opacity: 0, y: 10 }} animate={{ opacity: 1, y: 0 }} exit={{ opacity: 0 }} transition={{ type: 'spring', stiffness: 300, damping: 30 }} className="mb-5">
              <PreviewBlock s={s} />
            </motion.div>
          ))}
        </AnimatePresence>
      </div>
    </div>
  );
}

function PreviewBlock({ s }: { s: PreviewSection }) {
  const items = s.items ?? [];
  const head = s.title && <div className="mb-2 flex items-baseline justify-between px-4"><span className="font-display text-[17px]">{s.title}</span><span className="text-[10px] uppercase tracking-[0.08em] text-muted">View all</span></div>;
  switch (s.type) {
    case 'stories':
      return (
        <div className="scrollbar-none flex gap-3 overflow-x-auto px-4">
          {items.map((st) => (
            <div key={st.id} className="w-14 shrink-0 text-center">
              <div className="relative">
                <SourceRing source={st.source ?? 'editorial'}><MediaImage media={st.cover} ratio="1 / 1" className="rounded-full" sizes="56px" /></SourceRing>
                {st.source && st.source !== 'editorial' && <SourceBadge source={st.source} size={14} className="absolute -bottom-0.5 -right-0.5" />}
              </div>
              <div className="mt-1 truncate text-[9.5px]">{st.title}</div>
            </div>
          ))}
        </div>
      );
    case 'posts':
      return (
        <>
          {/* No heading: each card is framed in its source's colours, like the story rings. */}
          <div className="scrollbar-none flex snap-x gap-2 overflow-x-auto px-4 pt-2">
            {items.map((p) => {
              const src = ((p as { source?: string }).source === 'facebook' ? 'facebook' : 'instagram') as 'instagram' | 'facebook';
              const stops = SOURCE_RING[src].stops;
              return (
              <div key={p.id} className="relative w-[78%] shrink-0 snap-start">
                <div className="rounded-[7px] p-[2px]" style={{ background: `linear-gradient(45deg, ${stops.join(', ')})` }}>
                  <MediaImage media={p.slides?.[0] ?? null} ratio="4 / 5" sizes="240px" rounded="xs" />
                </div>
                <SourceBadge source={src} size={14} className="absolute right-1.5 top-1.5" />
                {(p.slideCount ?? 0) > 1 && <span className="absolute left-1.5 top-1.5 rounded-full bg-black/40 px-1.5 text-[9px] text-white">1/{p.slideCount}</span>}
                {p.caption && <div className="mt-1 line-clamp-2 text-[10px] leading-[13px]">{p.caption}</div>}
              </div>
              );
            })}
          </div>
        </>
      );
    case 'hero': {
      const b = items[0];
      return b ? <div className="relative mx-4"><MediaImage media={b.media} ratio="4 / 5" sizes="300px" /><div className="absolute inset-x-0 bottom-0 bg-gradient-to-t from-black/60 p-4 text-white"><div className="text-[9px] uppercase tracking-[0.1em]">{b.eyebrow}</div><div className="font-display text-[22px] leading-7">{b.title}</div><div className="mt-2 inline-block border-b border-white text-[11px]">{b.ctaLabel ?? 'Discover'}</div></div><div className="absolute right-3 top-3 flex gap-1">{items.map((x, i) => <span key={x.id} className={cn('h-1 rounded-full bg-white', i === 0 ? 'w-4' : 'w-1 opacity-60')} />)}</div></div> : null;
    }
    case 'collections':
      return <>{head}<div className="scrollbar-none flex gap-2 overflow-x-auto px-4">{items.map((c) => <div key={c.id} className="relative w-40 shrink-0"><MediaImage media={c.cover} ratio="4 / 5" sizes="160px" rounded="xs" /><div className="absolute inset-x-0 bottom-0 bg-gradient-to-t from-black/60 p-2 font-display text-[14px] text-white">{c.title}</div></div>)}</div></>;
    case 'category_bar':
      if ((s.style ?? 'menu') === 'menu') return <div className="mx-4 rounded-sm border border-dashed border-hairline px-3 py-2 text-[10.5px] text-muted">Categories open from the hanger button in the header · {items.length} categories</div>;
      return (
        <div className="scrollbar-none flex gap-1.5 overflow-x-auto px-4">
          <span className="flex h-7 shrink-0 items-center rounded-full bg-ink px-3 text-[10.5px] font-semibold text-on-ink">All</span>
          {items.map((c) => <span key={c.id} className="flex h-7 shrink-0 items-center gap-1 rounded-full border border-hairline bg-surface px-3 text-[10.5px]">{c.name}{c.hasChildren && <ChevronDown className="size-3 text-muted" strokeWidth={1.5} />}</span>)}
        </div>
      );
    case 'category_tiles':
      return <>{head}<div className="grid grid-cols-4 gap-2 px-4">{items.slice(0, 8).map((c) => <div key={c.id} className="flex flex-col items-center gap-1"><span className="flex size-12 items-center justify-center rounded-full bg-blush font-display text-sm">{c.name?.slice(0, 1)}</span><span className="truncate text-[9.5px]">{c.name}</span></div>)}</div></>;
    case 'drop_countdown':
      return s.drop ? <div className="mx-4 overflow-hidden rounded-md bg-ink text-on-ink">{s.drop.cover && <MediaImage media={s.drop.cover} ratio="16 / 9" rounded="none" sizes="300px" />}<div className="p-3"><div className="text-[9px] uppercase tracking-[0.1em] text-accent">{s.title ?? 'Coming soon'}</div><div className="font-display text-[18px]">{s.drop.title}</div>{s.drop.launchesAt && <DropClock to={s.drop.launchesAt} />}</div></div> : null;
    case 'brand_spotlight':
      return s.brand ? <>{head}<div className="mx-4 rounded-md bg-blush p-3"><div className="font-display text-[18px]">{s.brand.name}</div><p className="line-clamp-2 text-[10.5px] text-muted">{s.brand.story}</p><Rail items={items} /></div></> : null;
    case 'looks_teaser':
      return <>{head}<div className="scrollbar-none flex gap-2 overflow-x-auto px-4">{items.map((l) => <div key={l.id} className="w-24 shrink-0"><MediaImage media={l.media} ratio="9 / 16" sizes="96px" rounded="xs" /></div>)}</div></>;
    case 'banner': {
      const b = items[0];
      return b ? <div className="relative mx-4"><MediaImage media={b.media} ratio="16 / 9" sizes="300px" /><div className="absolute inset-0 flex items-end bg-gradient-to-t from-black/50 p-3 font-display text-[16px] text-white">{b.title}</div></div> : null;
    }
    default:
      return <>{head}<div className="px-4"><Rail items={items} /></div></>;
  }
}

function Rail({ items }: { items: Card_[] }) {
  return (
    <div className="scrollbar-none -mx-1 mt-1 flex gap-2 overflow-x-auto px-1">
      {items.map((p) => (
        <div key={p.id} className="w-[104px] shrink-0">
          <MediaImage media={p.cover} sizes="104px" rounded="xs" />
          <div className="mt-1 truncate text-[8.5px] uppercase tracking-[0.08em] text-muted">{p.brand?.name}</div>
          <div className="truncate text-[11px]">{p.title}</div>
          {p.price && <div className="font-display text-[12px] tabular">{fmtMoney(p.price.yourPrice, p.price.currency)}</div>}
        </div>
      ))}
    </div>
  );
}

function DropClock({ to }: { to: string }) {
  const now = useNow(1000);
  const ms = Math.max(0, new Date(to).getTime() - now);
  const parts = [Math.floor(ms / 86_400_000), Math.floor(ms / 3_600_000) % 24, Math.floor(ms / 60_000) % 60, Math.floor(ms / 1000) % 60];
  return (
    <div className="mt-2 flex gap-1.5">
      {parts.map((n, i) => <span key={i} className="flex w-9 flex-col items-center rounded-xs bg-on-ink/10 py-1"><span className="font-display text-[15px] tabular">{String(n).padStart(2, '0')}</span><span className="text-[7px] uppercase tracking-[0.1em] opacity-70">{['days', 'hrs', 'min', 'sec'][i]}</span></span>)}
    </div>
  );
}
