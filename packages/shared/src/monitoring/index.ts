/**
 * Error tracking helpers shared by the web shop and the admin (M10 §4). Same rules as the API
 * (apps/api/monitoring/sentry.py): personal data and credentials never leave the device or server.
 * Dependency-free so it runs in the browser, in Node and in the Edge runtime.
 */

export interface MonitoringConfig {
  enabled?: boolean;
  environment?: string;
  clientDsns?: Partial<Record<'web' | 'admin' | 'mobile' | 'rider', string>>;
  errorSampleRate?: number;
  tracesSampleRate?: number;
}

const REDACT = '[scrubbed]';
const SENSITIVE = new Set([
  'password', 'passwd', 'secret', 'token', 'authorization', 'cookie', 'session', 'sid', 'apikey', 'dsn', 'otp', 'pin',
  'msisdn', 'phone', 'email', 'lat', 'latitude', 'lng', 'lon', 'longitude', 'location', 'destination', 'coords',
  'address', 'landmark', 'notes', 'note', 'national', 'licence', 'plate', 'payout', 'body', 'text', 'hash', 'key',
]);
/** Sentry's own structure: never blanked, only pattern-scrubbed. */
const SAFE = new Set(['message', 'formatted', 'value', 'type', 'module', 'function', 'filename', 'abs_path', 'category', 'level', 'logger', 'context_line']);
const SPLIT = /[_\-.\s]+|(?<=[a-z0-9])(?=[A-Z])/;

export function isSensitiveKey(k: string): boolean {
  if (SAFE.has(k)) return false;
  if (k.toLowerCase().replace(/[_-]/g, '').includes('apikey')) return true;
  return k.split(SPLIT).some((w) => w && SENSITIVE.has(w.toLowerCase()));
}

export function scrubText(s: string): string {
  return s
    .replace(/eyJ[\w-]+\.[\w-]+\.[\w-]+/g, REDACT)
    .replace(/(bearer|token)\s+[\w.\-~+/=]{12,}/gi, REDACT)
    .replace(/(?<!\d)(\+?255|0)\d{9}(?!\d)/g, '[phone]')
    .replace(/-?\d{1,3}\.\d{4,}\s*,\s*-?\d{1,3}\.\d{4,}/g, '[location]')
    .replace(/[\w.+-]+@[\w-]+\.[\w.-]+/g, '[email]');
}

export function scrubValue(v: unknown, depth = 0): unknown {
  if (depth > 12) return v;
  if (typeof v === 'string') return scrubText(v);
  if (Array.isArray(v)) return v.map((x) => scrubValue(x, depth + 1));
  if (v && typeof v === 'object') {
    const out: Record<string, unknown> = {};
    for (const [k, x] of Object.entries(v)) out[k] = isSensitiveKey(k) && (x === null || typeof x !== 'object') ? REDACT : scrubValue(x, depth + 1);
    return out;
  }
  return v;
}

type Event = Record<string, unknown> & { request?: Record<string, unknown>; user?: Record<string, unknown> };

/** Sentry `beforeSend`: drop bodies and cookies, redact headers with credentials, keep the user as an id only. */
export function scrubEvent<E extends Event>(event: E): E {
  const req = event.request;
  if (req) {
    delete req.cookies;
    delete req.data;
    delete req.env;
    const h = req.headers as Record<string, string> | undefined;
    if (h) for (const k of Object.keys(h)) if (['authorization', 'cookie', 'x-admin-session', 'x-device-id', 'x-forwarded-for', 'x-real-ip'].includes(k.toLowerCase())) h[k] = REDACT;
    if (typeof req.url === 'string') req.url = scrubUrl(req.url);
    if (typeof req.query_string === 'string') req.query_string = scrubText(req.query_string);
  }
  if (event.user) event.user = event.user.id ? { id: event.user.id } : {};
  for (const k of ['extra', 'contexts', 'breadcrumbs', 'exception', 'message', 'tags', 'logentry']) if (k in event) (event as Record<string, unknown>)[k] = scrubValue(event[k]);
  return event;
}

/** Query values with sensitive names are redacted (`?token=…`, `?phone=…`); the rest is pattern-scrubbed. */
export function scrubUrl(url: string): string {
  const i = url.indexOf('?');
  if (i < 0) return scrubText(url);
  const qs = url.slice(i + 1).split('&').map((part) => {
    const [k, ...rest] = part.split('=');
    return isSensitiveKey(decodeURIComponent(k ?? '')) ? `${k}=${REDACT}` : `${k}${rest.length ? '=' + scrubText(rest.join('=')) : ''}`;
  });
  return `${scrubText(url.slice(0, i))}?${qs.join('&')}`;
}

export interface Dsn { protocol: string; host: string; projectId: string; publicKey: string; path: string }

export function parseDsn(dsn: string | undefined | null): Dsn | null {
  if (!dsn) return null;
  try {
    const u = new URL(dsn);
    const parts = u.pathname.split('/').filter(Boolean);
    const projectId = parts.pop();
    if (!u.username || !projectId) return null;
    return { protocol: u.protocol.replace(':', ''), host: u.host, projectId, publicKey: u.username, path: parts.length ? `/${parts.join('/')}` : '' };
  } catch {
    return null;
  }
}

/** Which DSN an app uses, or null when monitoring is off / no DSN is set. */
export function clientDsn(cfg: MonitoringConfig | undefined | null, app: 'web' | 'admin' | 'mobile' | 'rider'): string | null {
  if (!cfg?.enabled) return null;
  const dsn = cfg.clientDsns?.[app];
  return parseDsn(dsn) ? dsn! : null;
}

const uuid = () => (globalThis.crypto?.randomUUID?.() ?? `${Date.now().toString(16)}${Math.random().toString(16).slice(2)}`).replace(/-/g, '').slice(0, 32).padEnd(32, '0');

function frames(stack: string | undefined) {
  // V8 frames, innermost last as Sentry expects.
  return (stack ?? '')
    .split('\n')
    .slice(1)
    .map((l) => /at (?:(.+?) \()?(.+?):(\d+):(\d+)\)?$/.exec(l.trim()))
    .filter((m): m is RegExpExecArray => !!m)
    .map((m) => ({ function: m[1] ?? '?', filename: m[2], lineno: Number(m[3]), colno: Number(m[4]), in_app: !m[2]!.includes('node_modules') }))
    .reverse();
}

/**
 * Server-side report for Next's `onRequestError` (instrumentation.ts): one HTTP POST to Sentry's envelope endpoint.
 * The browser uses @sentry/browser; the server stays dependency-free because the DSN only becomes known at runtime.
 */
export async function reportServerError(
  dsn: string,
  err: unknown,
  info: { release: string; environment?: string; sampleRate?: number; tags?: Record<string, string>; request?: { path: string; method: string } },
): Promise<boolean> {
  const d = parseDsn(dsn);
  if (!d) return false;
  if (info.sampleRate !== undefined && Math.random() >= info.sampleRate) return false;
  const e = err instanceof Error ? err : new Error(String(err));
  const id = uuid();
  const event = scrubEvent({
    event_id: id,
    timestamp: Date.now() / 1000,
    platform: 'node',
    level: 'error',
    release: info.release,
    environment: info.environment ?? 'production',
    tags: { runtime: 'server', ...info.tags, ...((e as { digest?: string }).digest ? { digest: (e as { digest?: string }).digest! } : {}) },
    request: info.request ? { url: info.request.path, method: info.request.method } : undefined,
    exception: { values: [{ type: e.name, value: e.message, stacktrace: { frames: frames(e.stack) } }] },
  } as Event);
  const body = `${JSON.stringify({ event_id: id, sent_at: new Date().toISOString(), dsn })}\n${JSON.stringify({ type: 'event' })}\n${JSON.stringify(event)}`;
  try {
    const r = await fetch(`${d.protocol}://${d.host}${d.path}/api/${d.projectId}/envelope/`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/x-sentry-envelope', 'X-Sentry-Auth': `Sentry sentry_version=7, sentry_key=${d.publicKey}, sentry_client=smartwear-next/1.0` },
      body,
      signal: AbortSignal.timeout(3000),
    });
    return r.ok;
  } catch {
    return false;
  }
}
