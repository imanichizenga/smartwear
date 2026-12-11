import { en } from './en';
import { sw } from './sw';
import type { Locale } from '../enums';

export type MessageKey = keyof typeof en;
export const messages: Record<Locale, Record<MessageKey, string>> = { en, sw: { ...en, ...sw } };

/** Tiny interpolation: "Hello {{name}}" */
export function t(locale: Locale, key: MessageKey, vars?: Record<string, string | number>): string {
  // `key.one` is the singular form when count === 1.
  // Only the locale's own singular counts: Swahili without `key.one` uses its plural form, never English's "1 item".
  const one = vars?.count === 1 ? (`${key}.one` as MessageKey) : null;
  const own: Partial<Record<MessageKey, string>> = locale === 'sw' ? sw : en;
  const raw = (one && own[one]) || (messages[locale]?.[key] ?? en[key] ?? key);
  if (!vars) return raw;
  return raw.replace(/\{\{(\w+)\}\}/g, (_, k: string) => String(vars[k] ?? ''));
}

export function renderTemplate(template: string, vars: Record<string, string | number | null | undefined>): string {
  return template.replace(/\{\{(\w+)\}\}/g, (_, k: string) => (vars[k] == null ? '' : String(vars[k])));
}

export { en, sw };
