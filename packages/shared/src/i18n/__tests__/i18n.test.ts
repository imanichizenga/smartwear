import { describe, expect, it } from 'vitest';
import { en, sw, t } from '../index';

describe('i18n', () => {
  it('uses the singular only in the language that has one', () => {
    expect(t('en', 'checkout.items', { count: 1 })).toBe('1 item');
    expect(t('en', 'checkout.items', { count: 3 })).toBe('3 items');
    // Swahili has no `.one`: its plural form reads naturally for one ("Bidhaa 1"), never English's "1 item".
    expect(t('sw', 'checkout.items', { count: 1 })).toBe('Bidhaa 1');
  });

  it('has every user-facing key in Swahili (bar plural singulars, placeholders and the brand token)', () => {
    const skip = (k: string) => k.endsWith('.one') || k === 'brand.name' || k.endsWith('.placeholder');
    const missing = Object.keys(en).filter((k) => !skip(k) && !(k in sw));
    expect(missing).toEqual([]);
  });

  it('covers the delivery, chat and call strings (M5–M8)', () => {
    for (const k of ['call.inApp', 'call.fallback', 'call.incoming', 'chat.role.rider', 'chat.role.staff'] as const) expect(sw[k]).toBeTruthy();
  });
});
