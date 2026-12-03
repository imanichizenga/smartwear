import { BRAND_NAMES, DEFAULT_BRAND_VERSION, resolveBrandName, resolveBrandVersion, type BrandVersion } from '@smartwear/brand';

/** What the server read from `GET /v1/config/public` → `branding` (plain data so it can cross into the client). */
export interface BrandSeed {
  version: BrandVersion;
  name: string;
  /** Uploaded overrides (original files); null → the bundled Room Of Jeans files. */
  media: { intro: string | null; loader: string | null; logo: string | null };
}

export const DEFAULT_BRAND_SEED: BrandSeed = { version: DEFAULT_BRAND_VERSION, name: BRAND_NAMES[DEFAULT_BRAND_VERSION], media: { intro: null, loader: null, logo: null } };

/** `branding` section of the public config → seed. Missing/unknown values resolve to Room Of Jeans. */
export function brandSeedFrom(branding: Record<string, unknown> | null | undefined): BrandSeed {
  const version = resolveBrandVersion(branding?.brandVersion);
  const media = (branding?.brandMedia ?? {}) as Record<string, unknown>;
  const url = (k: string) => (typeof media[k] === 'string' && media[k] ? (media[k] as string) : null);
  return { version, name: resolveBrandName(version, typeof branding?.storeName === 'string' ? branding.storeName : null), media: { intro: url('intro'), loader: url('loader'), logo: url('logo') } };
}

