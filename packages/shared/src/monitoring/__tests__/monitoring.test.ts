import { describe, expect, it } from 'vitest';
import { clientDsn, isSensitiveKey, parseDsn, scrubEvent, scrubText, scrubUrl } from '..';

describe('error tracking scrubbing (M10 §4)', () => {
  it('matches the API rules for key names', () => {
    expect(['pin', 'accessToken', 'api_key', 'contactPhone', 'lat', 'location_details', 'idempotencyKey'].every(isSensitiveKey)).toBe(true);
    expect(['shipping', 'message', 'status', 'order_number', 'value'].some(isSensitiveKey)).toBe(false);
  });

  it('scrubs phones, coordinates, tokens and emails in text', () => {
    expect(scrubText('call +255712345678 or 0712345678 at -6.7712, 39.2401 Bearer abcdefghijklmnopqrs eyJa.eyJb.sig x@y.co')).toBe('call [phone] or [phone] at [location] [scrubbed] [scrubbed] [email]');
  });

  it('scrubs a whole event', () => {
    const e = scrubEvent({
      request: { url: 'https://shop/track?token=abc&page=2', headers: { Authorization: 'Bearer x', 'User-Agent': 'ua' }, cookies: { a: '1' }, data: { phone: '1' } },
      user: { id: 'u1', email: 'a@b.co', ip_address: '1.2.3.4' },
      extra: { order: { number: 'RJ-1', dropoff: { lat: -6.77, lng: 39.24 } } },
      exception: { values: [{ type: 'TypeError', value: 'no rider near -6.771234, 39.240112' }] },
    });
    expect(e.request).toEqual({ url: 'https://shop/track?token=[scrubbed]&page=2', headers: { Authorization: '[scrubbed]', 'User-Agent': 'ua' } });
    expect(e.user).toEqual({ id: 'u1' });
    expect(e.extra).toEqual({ order: { number: 'RJ-1', dropoff: { lat: '[scrubbed]', lng: '[scrubbed]' } } });
    expect((e.exception as { values: { value: string }[] }).values[0]!.value).toBe('no rider near [location]');
  });

  it('keeps plain URLs intact', () => {
    expect(scrubUrl('/orders/RJ-1?tab=items')).toBe('/orders/RJ-1?tab=items');
  });

  it('parses DSNs and picks the app DSN only when monitoring is on', () => {
    expect(parseDsn('https://pub@o1.ingest.de.sentry.io/42')).toEqual({ protocol: 'https', host: 'o1.ingest.de.sentry.io', projectId: '42', publicKey: 'pub', path: '' });
    expect(parseDsn('nonsense')).toBeNull();
    const cfg = { enabled: true, clientDsns: { web: 'https://pub@o1.ingest.sentry.io/7', admin: '' } };
    expect(clientDsn(cfg, 'web')).toBe('https://pub@o1.ingest.sentry.io/7');
    expect(clientDsn(cfg, 'admin')).toBeNull();
    expect(clientDsn({ ...cfg, enabled: false }, 'web')).toBeNull();
  });
});
