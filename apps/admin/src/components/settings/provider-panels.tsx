'use client';

import { useQuery } from '@tanstack/react-query';
import { BellRing, FlaskConical, Globe2, Monitor, Smartphone } from 'lucide-react';
import { LinkButton } from '@/components/ui/kit';
import { Card, CardHeader, Chip, Skeleton } from '@/components/ui/primitives';
import { api } from '@/lib/api';
import { cn } from '@/lib/cn';
import { fmtAgo } from '@/lib/format';

type Value = Record<string, unknown>;
interface MapLoad {
  status: 'ready' | 'failed';
  renderer: string;
  error: string;
  appVersion: string;
  at: string;
}
interface Telemetry {
  provider: 'google' | 'simulation';
  platforms: Record<'android' | 'ios' | 'web' | 'admin', MapLoad | null>;
}

const PLATFORMS = [
  { key: 'android', label: 'Android', icon: Smartphone },
  { key: 'ios', label: 'iPhone', icon: Smartphone },
  { key: 'web', label: 'Web shop', icon: Globe2 },
  { key: 'admin', label: 'Admin', icon: Monitor },
] as const;
const RENDERER: Record<string, string> = { google: 'Google Maps', leaflet: 'OpenStreetMap (dev)', osm: 'OpenStreetMap (dev)', plan: 'Plan view (no key)' };

/** A clear banner for the provider in use. */
function ProviderBanner({ simulation, title, body, action }: { simulation: boolean; title: string; body: string; action?: React.ReactNode }) {
  return (
    <div
      role="status"
      className={cn('mb-4 flex flex-wrap items-start gap-3 rounded-md border px-4 py-3.5', simulation ? 'border-accent/50 bg-accent-soft' : 'border-success/35 bg-success/8')}
    >
      <span className={cn('mt-0.5 flex size-8 shrink-0 items-center justify-center rounded-full', simulation ? 'bg-accent text-ink' : 'bg-success text-white')}>
        {simulation ? <FlaskConical className="size-4" strokeWidth={1.75} /> : <Globe2 className="size-4" strokeWidth={1.75} />}
      </span>
      <div className="min-w-0 flex-1">
        <div className="text-[14px] font-semibold">{title}</div>
        <p className="mt-0.5 text-[13px] text-muted">{body}</p>
      </div>
      {action}
    </div>
  );
}

/**
 * Settings → Google Maps: which provider serves search/routes (simulation until a key passes Test connection),
 * and the last map load reported by each app — so after adding the native key the owner sees devices render maps.
 */
export function MapsPanel({ value }: { value: Value }) {
  const t = useQuery({ queryKey: ['map-telemetry'], queryFn: () => api<Telemetry>('/admin/telemetry/map'), refetchInterval: 30_000 });
  const simulation = value.provider !== 'google';
  return (
    <>
      <ProviderBanner
        simulation={simulation}
        title={simulation ? 'Simulation — fake places and straight-ish routes' : 'Google Maps Platform is live'}
        body={
          simulation
            ? 'Search, addresses and routes come from a built-in list of real Dar es Salaam places — no key, no billing. Switch to Google after testing your key: save the server key, then press Test connection.'
            : 'Search, addresses and routes use your server key. Every failure shows a plain explanation under Test connection.'
        }
      />
      <Card className="mb-4">
        <CardHeader title="Last map load" description="Each app reports whether its map rendered (and the error if not)." />
        <ul className="grid divide-y divide-hairline sm:grid-cols-2 sm:divide-y-0 xl:grid-cols-4">
          {PLATFORMS.map(({ key, label, icon: Icon }) => {
            const p = t.data?.platforms[key] ?? null;
            return (
              <li key={key} className="flex gap-3 px-5 py-4 sm:border-r sm:border-hairline sm:last:border-r-0">
                <Icon className="mt-0.5 size-4 shrink-0 text-muted" strokeWidth={1.5} />
                <div className="min-w-0 flex-1 text-[13px]">
                  <div className="font-semibold">{label}</div>
                  <div className="mt-1.5">
                    {t.isPending ? <Skeleton className="h-5 w-16" /> : p ? <Chip tone={p.status === 'ready' ? 'success' : 'danger'} dot>{p.status === 'ready' ? 'OK' : 'Failed'}</Chip> : <Chip>No report</Chip>}
                  </div>
                  {p && (
                    <p className={cn('mt-1 break-words', p.status === 'failed' ? 'text-danger' : 'text-muted')}>
                      {p.status === 'failed' && p.error ? p.error : RENDERER[p.renderer] ?? p.renderer}
                      <span className="block text-xs text-subtle">{fmtAgo(p.at)}{p.appVersion ? ` · v${p.appVersion}` : ''}</span>
                    </p>
                  )}
                </div>
              </li>
            );
          })}
        </ul>
      </Card>
    </>
  );
}

/** Settings → Push: sandbox vs live, with a way into the outbox. */
export function PushPanel({ value }: { value: Value }) {
  const sandbox = value.provider === 'sandbox';
  return (
    <ProviderBanner
      simulation={sandbox}
      title={sandbox ? 'Sandbox — nothing leaves the server' : 'Live — notifications go to real phones'}
      body={sandbox ? 'Every notification (campaigns, product pushes, delivery updates, chat) is written to the Push outbox with a phone preview instead of being sent.' : 'Choose Sandbox under Sending to test campaigns and delivery alerts without notifying customers.'}
      action={<LinkButton href="/marketing/push-outbox" size="sm" icon={<BellRing strokeWidth={1.5} />}>Push outbox</LinkButton>}
    />
  );
}
