import 'server-only';
import { en } from '../../../../packages/shared/src/i18n/en';
import { sw } from '../../../../packages/shared/src/i18n/sw';

const EN = en as Record<string, string>;
const SW = sw as Record<string, string>;

/** Server-rendered pages (legal): the same catalogs and fallbacks as `translate` in lib/i18n. */
export function tServer(locale: 'en' | 'sw', key: string, vars?: Record<string, string | number>): string {
  const raw = (locale === 'sw' ? SW[key] : undefined) ?? EN[key] ?? key;
  return raw.replace(/\{\{(\w+)\}\}/g, (_, n: string) => (vars?.[n] == null ? '' : String(vars[n])));
}
