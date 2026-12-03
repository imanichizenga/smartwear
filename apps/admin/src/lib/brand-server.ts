import 'server-only';
import { cache } from 'react';
import { resolveBrandName, resolveBrandVersion } from '@smartwear/brand';
import type { BrandSeed } from './brand';

const API = process.env.API_INTERNAL_URL ?? process.env.NEXT_PUBLIC_API_URL ?? 'http://localhost:4000';

/**
 * Brand for this request. Not cached between requests: a Brand version saved in Settings shows on the very next
 * render (the settings page calls router.refresh()). Room Of Jeans when the API can't be reached.
 */
export const getServerBrand = cache(async (): Promise<BrandSeed> => {
  let b: Record<string, unknown> | undefined;
  try {
    const res = await fetch(`${API}/v1/config/public`, { cache: 'no-store', signal: AbortSignal.timeout(5000), headers: { Accept: 'application/json' } });
    if (res.ok) b = ((await res.json()) as { branding?: Record<string, unknown> }).branding;
  } catch {
    /* default below */
  }
  const version = resolveBrandVersion(b?.brandVersion);
  const media = (b?.brandMedia ?? {}) as Record<string, unknown>;
  const url = (k: string) => (typeof media[k] === 'string' && media[k] ? (media[k] as string) : null);
  return { version, name: resolveBrandName(version, typeof b?.storeName === 'string' ? b.storeName : null), media: { intro: url('intro'), loader: url('loader'), logo: url('logo') } };
});
