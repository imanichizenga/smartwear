'use client';

import { useState } from 'react';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { Download, Eraser, MapPinned } from 'lucide-react';
import { toast } from 'sonner';
import { ActionButton, Button } from '@/components/ui/button';
import { Dialog } from '@/components/ui/dialog';
import { Field, Input } from '@/components/ui/field';
import { Card, CardHeader, Checkbox, Chip, Skeleton } from '@/components/ui/primitives';
import { api, ApiError } from '@/lib/api';
import { downloadApiFile } from '@/lib/upload';
import { fmtAgo } from '@/lib/format';

type Obj = Record<string, unknown>;
interface LaunchState {
  appEnv: 'development' | 'staging' | 'production';
  demo: { customers: number; riders: number; orders: number; socialItems: number; socialAccounts: number };
  demoCleanedAt: string | null;
  maintenance: { on: boolean; message: string; messageSw: string };
  busy: boolean;
  waitlist: { count: number; recent: { phone: string; name: string; area: string; createdAt: string }[] };
}
const PHRASE = 'CLEAN DEMO DATA';

/** M10 §6 — Settings → Launch: environment, the soft-launch service area, demo data clean-up and the waitlist. */
export function LaunchPanel({ value, onChange }: { value: Obj; onChange: (v: Obj) => void }) {
  const qc = useQueryClient();
  const st = useQuery({ queryKey: ['launch'], queryFn: () => api<LaunchState>('/admin/launch') });
  const zones = useQuery({ queryKey: ['zones'], queryFn: () => api<{ items: { id: string; name: string; isActive?: boolean }[] }>('/admin/zones') });
  const [open, setOpen] = useState(false);
  const [phrase, setPhrase] = useState('');
  const chosen = new Set(((value.serviceAreaZoneIds as string[]) ?? []).map(String));
  const toggle = (id: string, on: boolean) => {
    const next = new Set(chosen);
    if (on) next.add(id);
    else next.delete(id);
    onChange({ ...value, serviceAreaZoneIds: [...next] });
  };
  const d = st.data;
  const demoLeft = d ? d.demo.orders + d.demo.riders + d.demo.customers + d.demo.socialItems : 0;

  async function clean() {
    try {
      await api('/admin/launch/clean-demo', { body: { confirm: phrase } });
      toast.success('Demo data removed', { description: 'Seeded riders, the demo customer, their orders and simulated posts are gone.' });
      setOpen(false);
      setPhrase('');
      await qc.invalidateQueries({ queryKey: ['launch'] });
    } catch (e) {
      toast.error(e instanceof ApiError ? e.message : 'Could not clean demo data');
    }
  }

  return (
    <div className="mb-6 grid gap-4" data-launch-panel>
      <Card>
        <CardHeader
          title="Where we are"
          description="Read from the server: the environment comes from APP_ENV in the API’s environment file."
          actions={d && <Chip tone={d.appEnv === 'production' ? 'success' : d.appEnv === 'staging' ? 'warning' : 'neutral'} dot>{d.appEnv}</Chip>}
        />
        <div className="grid gap-3 px-5 pb-5 text-[13px] sm:grid-cols-3">
          {!d ? <Skeleton className="h-10 sm:col-span-3" /> : (
            <>
              <p><span className="text-muted">Maintenance · </span>{d.maintenance.on ? <Chip tone="warning">On</Chip> : 'Off'} <span className="text-subtle">(Settings → Feature flags)</span></p>
              <p><span className="text-muted">Orders in progress · </span>{d.busy ? <Chip tone="warning">At the limit</Chip> : 'Below the limit'}</p>
              <p><span className="text-muted">Waiting for delivery · </span>{d.waitlist.count}</p>
            </>
          )}
        </div>
      </Card>

      <Card>
        <CardHeader title="Service area" description="Deliveries only inside the zones you tick. Shoppers elsewhere can still pick up in store, or leave their number to hear when you arrive. None ticked = every active zone." />
        <div className="flex flex-wrap gap-x-6 gap-y-3 px-5 pb-5" data-service-area>
          {zones.isLoading && <Skeleton className="h-6 w-64" />}
          {zones.data?.items.length === 0 && <p className="text-[13px] text-muted">No delivery zones yet — draw them under Delivery zones.</p>}
          {zones.data?.items.map((z) => (
            <label key={z.id} htmlFor={`zone-${z.id}`} className="inline-flex cursor-pointer items-center gap-2 text-[13px]">
              <Checkbox id={`zone-${z.id}`} label={z.name} checked={chosen.has(String(z.id))} onCheckedChange={(on) => toggle(String(z.id), on)} />
              <span className={z.isActive === false ? 'text-subtle' : ''}>{z.name}{z.isActive === false ? ' (off)' : ''}</span>
            </label>
          ))}
        </div>
      </Card>

      <Card>
        <CardHeader
          title="Waiting for delivery"
          description="People outside the service area who asked to be told when you deliver to them."
          actions={<ActionButton variant="secondary" size="sm" icon={<Download strokeWidth={1.5} />} onAction={() => downloadApiFile('/admin/launch/waitlist?format=csv', 'area-waitlist.csv').catch(() => toast.error('Could not export'))}>CSV</ActionButton>}
        />
        <ul className="divide-y divide-hairline px-5 pb-3 text-[13px]">
          {d?.waitlist.recent.length === 0 && <li className="py-3 text-muted">Nobody yet.</li>}
          {d?.waitlist.recent.map((w) => (
            <li key={w.phone + w.area} className="flex items-center gap-3 py-2.5">
              <MapPinned className="size-4 text-muted" strokeWidth={1.5} />
              <span className="font-medium">{w.area}</span>
              <span className="text-muted">{w.name || w.phone}</span>
              <span className="ml-auto text-subtle">{fmtAgo(w.createdAt)}</span>
            </li>
          ))}
        </ul>
      </Card>

      <Card>
        <CardHeader
          title="Demo data"
          description="For a staging database that becomes production: removes the seeded riders, the demo customer, their orders, deliveries, payments and chats, and simulated Instagram posts. Products, stores, zones, settings and admins stay. Runs once."
        />
        <div className="flex flex-wrap items-center gap-3 px-5 pb-5 text-[13px]">
          {!d ? <Skeleton className="h-8 w-72" /> : d.demoCleanedAt ? (
            <Chip tone="success" dot>Cleaned {fmtAgo(d.demoCleanedAt)}</Chip>
          ) : (
            <>
              <span className="text-muted" data-demo-summary>{d.demo.orders} orders · {d.demo.riders} riders · {d.demo.customers} demo customers · {d.demo.socialItems} simulated posts</span>
              <Button variant="danger" size="sm" icon={<Eraser strokeWidth={1.5} />} disabled={demoLeft === 0} onClick={() => setOpen(true)}>Clean demo data</Button>
            </>
          )}
        </div>
      </Card>

      <Dialog
        open={open}
        onOpenChange={setOpen}
        size="sm"
        title="Clean demo data?"
        description="This can’t be undone. Real customers and orders are never touched."
        footer={<><Button variant="ghost" onClick={() => setOpen(false)}>Keep it</Button><ActionButton variant="danger" disabled={phrase !== PHRASE} onAction={clean}>Remove demo data</ActionButton></>}
      >
        <div className="p-6">
          <Field label={`Type ${PHRASE} to confirm`}>{(id) => <Input id={id} value={phrase} autoComplete="off" onChange={(e) => setPhrase(e.target.value)} />}</Field>
        </div>
      </Dialog>
    </div>
  );
}
