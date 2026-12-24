'use client';

import { useRef, useState, type Dispatch, type SetStateAction } from 'react';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { BadgeCheck, MapPin, Plus, Save, Store as StoreIcon } from 'lucide-react';
import { toast } from 'sonner';
import { LiveMap, type MapMarker, type MapZone } from '@/components/maps/live-map';
import { ActionButton, Button } from '@/components/ui/button';
import { Dialog } from '@/components/ui/dialog';
import { Field, Input, Select } from '@/components/ui/field';
import { Card, Chip, EmptyState, PageHeader, Switch } from '@/components/ui/primitives';
import { api, ApiError } from '@/lib/api';
import { useCan } from '@/lib/admin-context';
import { cn } from '@/lib/cn';
import { circlePolygon, type LatLng } from '@/lib/geo';
import { GOOD_ACCURACY_M, RegisterLocation, type GpsFix } from './register-location';

type Hours = Record<string, [string, string][]>;
interface StoreRow {
  id: string;
  code: string;
  name: string;
  kind: string;
  address: string;
  area: string | null;
  city: string;
  location: LatLng;
  phone: string | null;
  email: string | null;
  hours: Hours;
  serviceableRadiusMeters: number;
  fulfilsDelivery: boolean;
  allowsPickup: boolean;
  isActive: boolean;
  registration: { accuracyMeters: number; at: string | null; by: string | null } | null;
}
type Draft = Partial<Omit<StoreRow, 'registration'>> & { location?: LatLng; registration?: { accuracyMeters: number } | null };

const GOLD = 'var(--sw-map-office)';
const DAYS = [['mon', 'Mon'], ['tue', 'Tue'], ['wed', 'Wed'], ['thu', 'Thu'], ['fri', 'Fri'], ['sat', 'Sat'], ['sun', 'Sun']] as const;
const DEFAULT_HOURS: Hours = { mon: [['09:00', '20:00']], tue: [['09:00', '20:00']], wed: [['09:00', '20:00']], thu: [['09:00', '20:00']], fri: [['09:00', '20:00']], sat: [['09:00', '20:00']], sun: [['10:00', '18:00']] };

export function StoresWorkspace() {
  const qc = useQueryClient();
  const canManage = useCan('stores.manage');
  const { data } = useQuery({ queryKey: ['stores'], queryFn: () => api<{ items: StoreRow[] }>('/admin/stores') });
  const [sel, setSel] = useState<string | null>(null);
  const [draft, setDraft] = useState<Draft | null>(null);
  const items = data?.items ?? [];

  const markers: MapMarker[] = items.map((s) => ({ id: s.id, kind: 'store', position: s.location, label: sel === s.id ? s.name : undefined, selected: sel === s.id, dimmed: !s.isActive, onClick: () => setSel(s.id) }));
  // Every delivering store's radius, so gaps in coverage are visible at a glance.
  const radii: MapZone[] = items.filter((s) => s.isActive && s.fulfilsDelivery && s.kind === 'store').map((s) => ({ id: `r-${s.id}`, name: '', polygon: circlePolygon(s.location, s.serviceableRadiusMeters), color: GOLD }));
  const [deleting, setDeleting] = useState<StoreRow | null>(null);

  const save = async () => {
    if (!draft) return;
    try {
      const body = { ...draft, registration: draft.registration ?? undefined };
      if (draft.id) await api(`/admin/stores/${draft.id}`, { method: 'PATCH', body });
      else await api('/admin/stores', { body: { city: 'Dar es Salaam', kind: 'store', fulfilsDelivery: true, allowsPickup: true, ...body } });
      toast.success(`${draft.name} saved`);
      setDraft(null);
      await qc.invalidateQueries({ queryKey: ['stores'] });
    } catch (e) {
      toast.error(e instanceof ApiError ? e.message : 'Could not save');
    }
  };

  return (
    <>
      <PageHeader
        title="Stores & offices"
        description="Every location that holds stock or hands over orders. Customers get their order from the nearest store that has the items and delivers to them; the gold rings show how far each store delivers."
        actions={canManage && <Button icon={<Plus strokeWidth={1.5} />} onClick={() => setDraft({ name: '', address: '', kind: 'store', hours: DEFAULT_HOURS, serviceableRadiusMeters: 15000, isActive: true, fulfilsDelivery: true, allowsPickup: true })}>Add location</Button>}
      />
      <div className="grid items-start gap-4 lg:grid-cols-[minmax(0,1fr)_400px]">
        <Card className="overflow-hidden">
          <LiveMap className="h-[520px]" markers={markers} zones={radii} fitKey={String(items.length)} />
        </Card>
        <Card>
          {items.length === 0 ? (
            <EmptyState icon={<StoreIcon />} title="No locations yet" body="Add your first store so deliveries can be priced and dispatched." />
          ) : (
            <ul className="divide-y divide-hairline">
              {items.map((s) => (
                <li key={s.id} className="flex items-center">
                  <button type="button" onClick={() => setSel(s.id)} className={cn('flex min-w-0 flex-1 items-start gap-3 px-5 py-4 text-left transition-colors', sel === s.id ? 'bg-accent-soft/60' : 'hover:bg-ink/[0.025]')}>
                    <span className="mt-0.5 flex size-8 shrink-0 items-center justify-center rounded-full bg-map-office text-white"><StoreIcon className="size-4" strokeWidth={1.75} /></span>
                    <div className="min-w-0 flex-1">
                      <div className="flex items-center gap-2 text-sm font-semibold">{s.name} {!s.isActive && <Chip>Inactive</Chip>}</div>
                      <div className="truncate text-xs text-muted">{s.address}</div>
                      <div className="mt-1.5 flex flex-wrap gap-1.5">
                        {s.fulfilsDelivery && <Chip tone="ink">Delivers</Chip>}
                        {s.allowsPickup && <Chip>Pickup</Chip>}
                        <Chip>{(s.serviceableRadiusMeters / 1000).toFixed(0)} km</Chip>
                      </div>
                      {s.registration ? (
                        <p className="mt-1.5 flex items-center gap-1 text-[11px] text-success">
                          <BadgeCheck className="size-3.5" strokeWidth={1.75} /> Registered on site ±{Math.round(s.registration.accuracyMeters)} m{s.registration.at ? ` · ${new Date(s.registration.at).toLocaleDateString('en-GB', { day: 'numeric', month: 'short' })}` : ''}{s.registration.by ? ` · ${s.registration.by}` : ''}
                        </p>
                      ) : (
                        <p className="mt-1.5 text-[11px] text-subtle">Pin set by hand</p>
                      )}
                    </div>
                  </button>
                  {canManage && (
                    <div className="flex flex-col gap-2 pr-4 text-xs font-semibold">
                      <button type="button" onClick={() => setDraft({ ...s, registration: undefined })}>Edit</button>
                      <button type="button" className="text-red-600" onClick={() => setDeleting(s)}>Delete</button>
                    </div>
                  )}
                </li>
              ))}
            </ul>
          )}
        </Card>
      </div>
      {deleting && <DeleteStore store={deleting} close={() => setDeleting(null)} done={() => {
        if (sel === deleting.id) setSel(null);
        setDeleting(null);
        void qc.invalidateQueries();
        toast.success(deleting.name + ' deleted');
      }} />}
      {draft && <StoreDialog draft={draft} setDraft={setDraft} onSave={save} />}
    </>
  );
}

function StoreDialog({ draft, setDraft, onSave }: { draft: Draft; setDraft: Dispatch<SetStateAction<Draft | null>>; onSave: () => Promise<void> }) {
  const [fix, setFix] = useState<GpsFix | null>(null);
  const selection = useRef(0);
  const [query, setQuery] = useState('');
  const [gpsKey, setGpsKey] = useState(0);
  const [busy, setBusy] = useState(false);
  type Result = { primary: string; secondary: string; placeId?: string; location?: LatLng };
  const [results, setResults] = useState<{ items: Result[]; session: string }>();
  const search = async () => {
    if (busy || !query.trim()) return;
    setBusy(true);
    try {
      const data = await api<{ items: Result[]; session: string }>('/maps/search', { query: { q: query.trim() } });
      setResults({ ...data, items: data.items.filter((item) => item.location || item.placeId) });
    } catch {
      toast.error('Search failed. Try again or drop a pin on the map.');
    } finally {
      setBusy(false);
    }
  };
  const choose = async (item: Result) => {
    const version = ++selection.current;
    setBusy(true);
    try {
      const place: LatLng & { address?: string; area?: string } = item.location ??
        await api<LatLng & { address?: string; area?: string }>(`/maps/places/${encodeURIComponent(item.placeId!)}`, { query: { session: results?.session } });
      if (selection.current !== version) return;
      setFix(null);
      setGpsKey((key) => key + 1);
      setDraft((current) => current && ({
        ...current, location: { lat: place.lat, lng: place.lng }, registration: undefined,
        address: place.address || item.secondary || item.primary, area: place.area || null,
      }));
      setResults(undefined);
      setQuery(item.primary);
    } catch {
      toast.error('Could not locate this place. Try another result.');
    } finally {
      setBusy(false);
    }
  };
  const move = (location: LatLng) => {
    selection.current++;
    set({ location, registration: undefined });
  };
  const reg = draft.registration;
  const set = (patch: Partial<Draft>) => setDraft({ ...draft, ...patch });

  const applyFix = async (f: GpsFix) => {
    const version = ++selection.current;
    const next: Draft = { ...draft, location: { lat: f.lat, lng: f.lng }, registration: { accuracyMeters: f.accuracy } };
    setDraft(next);
    // Pre-fill the address from the maps provider (only empty fields; the admin's text always wins).
    try {
      const r = await api<{ address?: string; area?: string }>('/maps/reverse', { query: { lat: f.lat, lng: f.lng } });
      if (selection.current === version) setDraft((d) => d && ({ ...d, address: d.address || r.address || '', area: d.area || r.area || null }));
    } catch {
      /* the pin is what matters */
    }
  };

  const ring = fix ?? (draft.location && reg ? { ...draft.location, accuracy: reg.accuracyMeters } : null);
  const zones: MapZone[] = ring ? [{ id: 'acc', name: '', polygon: circlePolygon(ring, Math.max(ring.accuracy, 3)), color: ring.accuracy <= GOOD_ACCURACY_M ? 'var(--sw-success)' : 'var(--sw-warning)' }] : [];
  const markers: MapMarker[] = [
    ...(fix ? [{ id: 'gps', kind: 'client' as const, position: fix, label: 'You' }] : []),
    ...(draft.location ? [{ id: 'pin', kind: 'store' as const, position: draft.location, label: draft.name || 'New location', onDragEnd: move }] : []),
  ];
  const hours = draft.hours ?? DEFAULT_HOURS;

  return (
    <Dialog
      open
      onOpenChange={(v) => !v && setDraft(null)}
      size="lg"
      title={draft.id ? `Edit ${draft.name}` : 'Add a location'}
      description="Search for the shop, use your GPS on site, or click the map. Drag the pin to the collection point."
      footer={
        <>
          <Button variant="ghost" onClick={() => setDraft(null)}>Cancel</Button>
          <ActionButton icon={<Save strokeWidth={1.5} />} onAction={onSave} disabled={busy || !draft.location || !draft.name || !draft.address}>Save location</ActionButton>
        </>
      }
    >
      <div className="grid gap-5 md:grid-cols-2">
        <div className="flex flex-col gap-4">
          <Field label="Store name" help="Shown to customers: “Delivering from …”">{(id) => <Input id={id} value={draft.name ?? ''} onChange={(e) => set({ name: e.target.value })} placeholder="Room Of Jeans · Masaki" />}</Field>
          <div className="grid grid-cols-2 gap-3">
            <Field label="Code" optional help={draft.id ? 'Fixed once created' : 'Short id for reports'}>{(id) => <Input id={id} value={draft.code ?? ''} disabled={!!draft.id} onChange={(e) => set({ code: e.target.value })} placeholder="masaki" />}</Field>
            <Field label="Type">
              {(id) => (
                <Select id={id} value={draft.kind ?? 'store'} onChange={(e) => set({ kind: e.target.value })}>
                  <option value="store">Store</option>
                  <option value="warehouse">Warehouse</option>
                  <option value="office">Office</option>
                </Select>
              )}
            </Field>
          </div>
          <Field label="Address">{(id) => <Input id={id} value={draft.address ?? ''} onChange={(e) => set({ address: e.target.value })} placeholder="Haile Selassie Rd, Masaki" />}</Field>
          <div className="grid grid-cols-2 gap-3">
            <Field label="Area" optional>{(id) => <Input id={id} value={draft.area ?? ''} onChange={(e) => set({ area: e.target.value })} placeholder="Masaki" />}</Field>
            <Field label="Phone" optional>{(id) => <Input id={id} value={draft.phone ?? ''} onChange={(e) => set({ phone: e.target.value })} placeholder="+255 7…" />}</Field>
          </div>
          <Field label="Marketing radius" help="kilometres from the store for nearby promotions">{(id) => <Input id={id} inputMode="decimal" value={String((draft.serviceableRadiusMeters ?? 15000) / 1000)} onChange={(e) => set({ serviceableRadiusMeters: Math.round((parseFloat(e.target.value) || 0) * 1000) })} />}</Field>
          <div className="flex flex-col gap-3 rounded-md border border-hairline p-3 text-[13px]">
            {([['fulfilsDelivery', 'Delivers to customers'], ['allowsPickup', 'Customers can collect here'], ['isActive', 'Active']] as const).map(([k, l]) => (
              <label key={k} className="flex items-center justify-between gap-3 font-semibold">{l}<Switch checked={!!draft[k]} onCheckedChange={(v) => set({ [k]: v })} label={l} /></label>
            ))}
          </div>
          <HoursEditor hours={hours} onChange={(h) => set({ hours: h })} />
        </div>
        <div className="flex flex-col gap-3">
          <Field label="Search for a store or address">
            {(id) => (
              <div className="flex gap-2">
                <Input id={id} placeholder="Place, street or coordinates" value={query} disabled={busy}
                  onChange={(e) => { setQuery(e.target.value); setResults(undefined); }}
                  onKeyDown={(e) => { if (e.key === 'Enter') { e.preventDefault(); void search(); } }} />
                <Button type="button" disabled={busy || !query.trim()} onClick={() => void search()}>{busy ? 'Looking…' : 'Search'}</Button>
              </div>
            )}
          </Field>
          {results && (
            <div className="max-h-44 overflow-auto text-sm" aria-live="polite">
              {!results.items.length && 'No places found. Try a nearby landmark or coordinates.'}
              {results.items.map((item, index) => (
                <button key={index} type="button" disabled={busy} onClick={() => void choose(item)}
                  className="block w-full rounded-md p-2 text-left hover:bg-accent-soft">
                  {item.primary}<span className="block text-xs text-muted">{item.secondary}</span>
                </button>
              ))}
            </div>
          )}
          <RegisterLocation key={gpsKey} onFix={setFix} onUse={(f) => void applyFix(f)} used={!!reg} />
          <div className="overflow-hidden rounded-md border border-hairline">
            <LiveMap className="h-[340px]" layers={{ satellite: true }} markers={markers} zones={zones} fitKey={`${draft.id ?? 'new'}:${gpsKey}:${reg?.accuracyMeters ?? ''}:${fix ? 'gps' : ''}`} onMapClick={move} />
          </div>
          <p className="flex items-center gap-1.5 text-xs text-muted tabular">
            <MapPin className="size-3.5" strokeWidth={1.5} />
            {draft.location ? `${draft.location.lat.toFixed(5)}, ${draft.location.lng.toFixed(5)}` : 'No pin yet — register or click the map'}
            {reg && <span className="ml-auto text-success">GPS ±{Math.round(reg.accuracyMeters)} m</span>}
          </p>
        </div>
      </div>
    </Dialog>
  );
}

function HoursEditor({ hours, onChange }: { hours: Hours; onChange: (h: Hours) => void }) {
  return (
    <fieldset className="flex flex-col gap-1.5 rounded-md border border-hairline p-3">
      <legend className="px-1 text-[13px] font-semibold">Opening hours</legend>
      {DAYS.map(([d, label]) => {
        const slot = hours[d]?.[0];
        return (
          <div key={d} className="grid grid-cols-[40px_1fr_1fr_auto] items-center gap-2 text-[13px]">
            <span className="font-semibold">{label}</span>
            <Input aria-label={`${label} opens`} type="time" value={slot?.[0] ?? ''} disabled={!slot} onChange={(e) => onChange({ ...hours, [d]: [[e.target.value, slot?.[1] ?? '20:00']] })} className="h-8" />
            <Input aria-label={`${label} closes`} type="time" value={slot?.[1] ?? ''} disabled={!slot} onChange={(e) => onChange({ ...hours, [d]: [[slot?.[0] ?? '09:00', e.target.value]] })} className="h-8" />
            <Switch checked={!!slot} onCheckedChange={(v) => onChange({ ...hours, [d]: v ? [['09:00', '20:00']] : [] })} label={`${label} open`} />
          </div>
        );
      })}
    </fieldset>
  );
}


type Impact = {
  confirmation: string; units: number; levels: number; movements: number; riders: number;
  orders: number; deliveries: number; transfers: number; blocked: boolean;
};

function DeleteStore({ store, close, done }: { store: StoreRow; close: () => void; done: () => void }) {
  const [text, setText] = useState('');
  const [busy, setBusy] = useState(false);
  const path = '/admin/stores/' + store.id;
  const preview = useQuery({ queryKey: ['store-delete', store.id], queryFn: () => api<Impact>(path), gcTime: 0 });
  const impact = preview.data;
  const remove = async () => {
    if (!impact || text !== impact.confirmation || busy || impact.blocked) return;
    setBusy(true);
    try {
      await api(path, { method: 'DELETE', body: { confirmation: text, impact } });
      done();
    } catch (error) {
      toast.error(error instanceof ApiError ? error.message : 'Could not delete store');
      setBusy(false);
      setText('');
      void preview.refetch();
    }
  };
  return <Dialog open onOpenChange={v => { if (!v && !busy) close(); }} title={'Delete ' + store.name + '?'}
    description="This permanently removes the store from operations. You cannot undo this."
    footer={<><Button variant="ghost" disabled={busy} onClick={close}>Cancel</Button>
      <Button variant="danger" pending={busy} disabled={!impact || impact.blocked || text !== impact.confirmation || preview.isFetching || preview.isError} onClick={remove}>Delete store and related data</Button></>}>
    {!impact ? <p>{preview.isError ? 'Could not check related records. Close and try again.' : 'Checking related records…'}</p> :
      <div className="grid gap-4 text-sm">
        <p className="rounded-md bg-danger-soft p-3 text-danger">Deletes {impact.levels} inventory records ({impact.units} units) and {impact.movements} stock movements. Unassigns {impact.riders} riders.</p>
        <p>Products, variants, media and rider accounts are kept. Historical records stay available ({impact.orders} orders, {impact.deliveries} deliveries, {impact.transfers} transfers).</p>
        {impact.blocked ? <p role="alert" className="text-danger">Resolve open orders, deliveries, transfers or stock reservations before deleting this store.</p> :
          <label>Type <strong className="select-all font-mono">{impact.confirmation}</strong> to confirm
            <Input autoComplete="off" spellCheck={false} value={text} onChange={e => setText(e.target.value)} />
          </label>}
      </div>}
  </Dialog>;
}
