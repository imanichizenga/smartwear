import 'server-only';
import { cache } from 'react';
import { brandSeedFrom, type BrandSeed } from './brand-seed';
import { serverGet } from './server';

/** Brand for this request, from the public config (revalidated every 60 s; Room Of Jeans when the API is down). */
export const getServerBrand = cache(async (): Promise<BrandSeed> => {
  const cfg = await serverGet<{ branding?: Record<string, unknown> }>('/config/public', 60);
  return brandSeedFrom(cfg?.branding);
});
