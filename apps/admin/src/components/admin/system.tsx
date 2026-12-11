'use client';

import { useState } from 'react';
import { useInfiniteQuery, useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { Activity, BellOff, CircleCheck, CircleHelp, CircleX, RefreshCw, Settings, TriangleAlert } from 'lucide-react';
import { toast } from 'sonner';
import { ActionButton, Button } from '@/components/ui/button';
import { LinkButton, LoadMore, RowsSkeleton, Tabs } from '@/components/ui/kit';
import { Card, CardHeader, Chip, EmptyState, PageHeader, Skeleton, type Tone } from '@/components/ui/primitives';
import { useCan } from '@/lib/admin-context';
import { api, ApiError } from '@/lib/api';
import { cn } from '@/lib/cn';
import { fmtAgo, fmtDateTime } from '@/lib/format';

type State = 'ok' | 'warning' | 'down' | 'unknown';
interface Component { key: string; title: string; state: State; detail: string }
interface Probe { key?: string; title: string; ok: boolean; message: string; checkedAt: string; url?: string; ms?: number }
export interface Alert {
  id: number; key: string; kind: string; severity: 'info' | 'warning' | 'critical'; title: string; detail: string; status: 'open' | 'resolved';
  openedAt: string; lastSeenAt: string; resolvedAt: string | null; occurrences: number; notifiedAt: string | null; acknowledgedAt: string | null; acknowledgedBy: string | null;
}
interface Health {
  enabled: boolean; environment: string; release: string; checkedAt: string;
  components: Component[]; uptime: Probe[]; integrations: Probe[];
  errorTracking: Record<'api' | 'web' | 'admin' | 'mobile' | 'rider', boolean>;
  notify: { emails: number; phones: number; smtp: boolean };
  openAlerts: Alert[]; counts: { open: number; critical: number };
}

const STATE: Record<State, { tone: Tone; label: string; icon: typeof CircleCheck }> = {
  ok: { tone: 'success', label: 'OK', icon: CircleCheck },
  warning: { tone: 'warning', label: 'Attention', icon: TriangleAlert },
  down: { tone: 'danger', label: 'Down', icon: CircleX },
  unknown: { tone: 'neutral', label: 'Unknown', icon: CircleHelp },
};
const SEVERITY: Record<Alert['severity'], Tone> = { critical: 'danger', warning: 'warning', info: 'info' };
const APPS: [keyof Health['errorTracking'], string][] = [['api', 'API + jobs'], ['web', 'Web shop'], ['admin', 'Admin'], ['mobile', 'Shopping app'], ['rider', 'Rider app']];

function StateRow({ title, state, detail, meta }: { title: string; state: State; detail?: string; meta?: string }) {
  const s = STATE[state];
  const Icon = s.icon;
  return (
    <li className="flex items-center gap-3 px-5 py-3">
      <Icon className={cn('size-[18px] shrink-0', state === 'ok' ? 'text-success' : state === 'warning' ? 'text-warning' : state === 'down' ? 'text-danger' : 'text-subtle')} strokeWidth={1.75} aria-hidden />
      <div className="min-w-0 flex-1">
        <div className="text-[13.5px] font-semibold">{title}</div>
        {detail && <div className="truncate text-xs text-muted" title={detail}>{detail}</div>}
      </div>
      {meta && <span className="hidden text-[11px] text-subtle tabular sm:block">{meta}</span>}
      <Chip tone={s.tone} dot>{s.label}</Chip>
    </li>
  );
}

function AlertRow({ a, onAck }: { a: Alert; onAck?: (a: Alert) => Promise<unknown> }) {
  return (
    <li className="flex flex-wrap items-start gap-x-4 gap-y-2 px-5 py-4" data-testid={`alert-${a.key}`}>
      <Chip tone={a.status === 'resolved' ? 'neutral' : SEVERITY[a.severity]} dot>{a.status === 'resolved' ? 'Resolved' : a.severity === 'critical' ? 'Critical' : a.severity === 'warning' ? 'Warning' : 'Info'}</Chip>
      <div className="min-w-0 flex-1 basis-64">
        <div className="text-[13.5px] font-semibold">{a.title}</div>
        {a.detail && <p className="mt-0.5 text-[13px] text-muted">{a.detail}</p>}
        <p className="mt-1 text-[11.5px] text-subtle tabular">
          Since {fmtDateTime(a.openedAt)}
          {a.status === 'resolved' && a.resolvedAt ? ` · resolved ${fmtDateTime(a.resolvedAt)}` : ` · last seen ${fmtAgo(a.lastSeenAt)}`}
          {a.occurrences > 1 ? ` · seen ${a.occurrences}×` : ''}
          {a.acknowledgedBy ? ` · ${a.acknowledgedBy} is on it` : ''}
        </p>
      </div>
      {onAck && a.status === 'open' && !a.acknowledgedAt && (
        <ActionButton size="sm" variant="secondary" icon={<BellOff strokeWidth={1.5} />} onAction={() => onAck(a)}>
          I’m on it
        </ActionButton>
      )}
    </li>
  );
}

function History() {
  const [tab, setTab] = useState<'all' | 'open' | 'resolved'>('all');
  const q = useInfiniteQuery({
    queryKey: ['system-alerts', tab],
    queryFn: ({ pageParam }) => api<{ items: Alert[]; nextCursor: string | null }>('/admin/system/alerts', { query: { status: tab === 'all' ? undefined : tab, cursor: pageParam } }),
    initialPageParam: undefined as string | undefined,
    getNextPageParam: (p) => p.nextCursor ?? undefined,
  });
  const rows = q.data?.pages.flatMap((p) => p.items) ?? [];
  return (
    <Card className="overflow-hidden">
      <CardHeader title="Alert history" description="Every problem the checks found, when it started and when it cleared." />
      <div className="border-b border-hairline px-5 pb-3">
        <Tabs id="alert-history" tabs={[{ key: 'all', label: 'All' }, { key: 'open', label: 'Open' }, { key: 'resolved', label: 'Resolved' }]} value={tab} onChange={setTab} />
      </div>
      {q.isPending ? <RowsSkeleton rows={4} /> : rows.length === 0 ? (
        <EmptyState icon={<Activity />} title="No alerts yet" body="When a check finds a problem it appears here, and the people in Settings → Monitoring are told." />
      ) : (
        <ol className="divide-y divide-hairline">{rows.map((a) => <AlertRow key={a.id} a={a} />)}</ol>
      )}
      <LoadMore hasMore={q.hasNextPage} onMore={() => q.fetchNextPage()} />
    </Card>
  );
}

export function SystemHealth() {
  const qc = useQueryClient();
  const canManage = useCan('settings.manage');
  const q = useQuery({ queryKey: ['system'], queryFn: () => api<Health>('/admin/system'), refetchInterval: 30_000 });
  const ack = useMutation({
    mutationFn: (a: Alert) => api<Alert>(`/admin/system/alerts/${a.id}/acknowledge`, { method: 'POST' }),
    onSuccess: () => { toast.success('Reminders stopped for this alert'); void qc.invalidateQueries({ queryKey: ['system'] }); void qc.invalidateQueries({ queryKey: ['system-alerts'] }); },
    onError: (e) => toast.error(e instanceof ApiError ? e.message : 'Could not update the alert'),
  });
  const runNow = async () => {
    try {
      const r = await api<{ problems: number; opened: number; resolved: number }>('/admin/system/check', { method: 'POST' });
      toast.success(r.problems ? `${r.problems} problem${r.problems > 1 ? 's' : ''} found` : 'Everything checked out');
    } catch (e) {
      toast.error(e instanceof ApiError ? e.message : 'Checks could not run');
    }
    await qc.invalidateQueries({ queryKey: ['system'] });
    await qc.invalidateQueries({ queryKey: ['system-alerts'] });
  };
  const d = q.data;
  const worst: State = !d ? 'unknown' : d.counts.critical || d.components.some((c) => c.state === 'down') ? 'down' : d.counts.open || d.components.some((c) => c.state === 'warning') ? 'warning' : 'ok';

  return (
    <>
      <PageHeader
        title="System health"
        description="Is everything running? Live state of the servers, jobs and integrations, and every alert the checks have raised."
        actions={
          <div className="flex gap-2">
            <LinkButton href="/settings/monitoring" variant="ghost" icon={<Settings strokeWidth={1.5} />}>Alerts & error tracking</LinkButton>
            {canManage && <ActionButton variant="secondary" icon={<RefreshCw strokeWidth={1.5} />} onAction={runNow}>Check now</ActionButton>}
          </div>
        }
      />
      {!d ? (
        <div className="grid gap-4 lg:grid-cols-2"><Skeleton className="h-64" /><Skeleton className="h-64" /></div>
      ) : (
        <div className="flex flex-col gap-4">
          <Card className={cn('flex flex-wrap items-center gap-4 p-5', worst === 'down' ? 'border-danger/40' : worst === 'warning' ? 'border-warning/40' : '')} data-testid="system-summary">
            <span className={cn('grid size-11 place-items-center rounded-full', worst === 'ok' ? 'bg-success-soft text-success' : worst === 'warning' ? 'bg-warning-soft text-warning' : worst === 'down' ? 'bg-danger-soft text-danger' : 'bg-ink/5 text-subtle')}>
              {(() => { const I = STATE[worst].icon; return <I className="size-5" strokeWidth={1.75} />; })()}
            </span>
            <div className="min-w-0 flex-1">
              <div className="text-lg font-semibold">
                {worst === 'ok' ? 'All systems normal' : worst === 'down' ? `${d.counts.critical || 'A'} critical problem${d.counts.critical > 1 ? 's' : ''}` : `${d.counts.open || 'Something'} needs attention`}
              </div>
              <div className="text-xs text-muted tabular">
                {d.environment} · release <span className="font-mono">{d.release.slice(0, 12)}</span> · checked {fmtAgo(d.checkedAt)}
              </div>
            </div>
            {!d.enabled && (
              <div className="flex items-center gap-3 rounded-sm bg-warning-soft px-3 py-2 text-[13px] text-warning">
                Monitoring is off: no checks run and nobody is alerted.
                {canManage && <LinkButton href="/settings/monitoring" size="sm" variant="secondary">Turn on</LinkButton>}
              </div>
            )}
          </Card>

          {d.openAlerts.length > 0 && (
            <Card className="overflow-hidden" data-testid="open-alerts">
              <CardHeader title="Open alerts" description={`${d.notify.emails} email and ${d.notify.phones} SMS recipient${d.notify.phones === 1 ? '' : 's'} are told when an alert opens, every few hours while it stays open, and when it clears.`} />
              <ol className="divide-y divide-hairline">{d.openAlerts.map((a) => <AlertRow key={a.id} a={a} onAck={(x) => ack.mutateAsync(x)} />)}</ol>
            </Card>
          )}

          <div className="grid grid-cols-1 items-start gap-4 lg:grid-cols-2 [&>*]:min-w-0">
            <Card className="overflow-hidden">
              <CardHeader title="Servers and jobs" />
              <ul className="divide-y divide-hairline">{d.components.map((c) => <StateRow key={c.key} title={c.title} state={c.state} detail={c.detail} />)}</ul>
            </Card>
            <div className="flex flex-col gap-4">
              <Card className="overflow-hidden">
                <CardHeader title="Uptime" description="Checked every minute from the server. A full outage is caught by the external monitor (docs/MONITORING.md)." />
                {d.uptime.length ? (
                  <ul className="divide-y divide-hairline">{d.uptime.map((u) => <StateRow key={u.title} title={u.title} state={u.ok ? 'ok' : 'down'} detail={u.message} meta={fmtAgo(u.checkedAt)} />)}</ul>
                ) : <p className="px-5 pb-5 text-[13px] text-muted">Not checked yet. Set the public web, admin and API addresses, then turn monitoring on.</p>}
              </Card>
              <Card className="overflow-hidden">
                <CardHeader title="Integrations" description="Tested on a schedule without sending anything." />
                {d.integrations.length ? (
                  <ul className="divide-y divide-hairline">{d.integrations.map((i) => <StateRow key={i.key} title={i.title} state={i.ok ? 'ok' : 'down'} detail={i.message} meta={fmtAgo(i.checkedAt)} />)}</ul>
                ) : <p className="px-5 pb-5 text-[13px] text-muted">Not checked yet.</p>}
              </Card>
              <Card className="p-5">
                <div className="mb-3 text-[13px] font-semibold">Error tracking</div>
                <div className="flex flex-wrap gap-2">
                  {APPS.map(([k, label]) => <Chip key={k} tone={d.errorTracking[k] ? 'success' : 'neutral'} dot>{label}{d.errorTracking[k] ? '' : ' · off'}</Chip>)}
                </div>
                {!d.notify.smtp && <p className="mt-3 text-xs text-muted">Alert emails need SMTP in Settings → Monitoring.</p>}
              </Card>
            </div>
          </div>

          <History />
        </div>
      )}
      {q.isError && <Button className="mt-4" variant="secondary" onClick={() => q.refetch()}>Try again</Button>}
    </>
  );
}
