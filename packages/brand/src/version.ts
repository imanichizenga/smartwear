/**
 * Which brand the apps show. Stored in Admin → Settings → Business & branding (`branding.brandVersion`) and served
 * by `GET /v1/config/public`. Room Of Jeans is the default; "atelier" is the classic SmartWear Atelier A brand.
 */
export const BRAND_VERSIONS = ['roomofjeans', 'atelier'] as const;
export type BrandVersion = (typeof BRAND_VERSIONS)[number];
export const DEFAULT_BRAND_VERSION: BrandVersion = 'roomofjeans';

export const BRAND_NAMES: Record<BrandVersion, string> = { roomofjeans: 'Room Of Jeans', atelier: 'SmartWear' };

/** Anything (missing config, an old API, a typo) that is not a known version resolves to the default. */
export function resolveBrandVersion(v: unknown): BrandVersion {
  return typeof v === 'string' && (BRAND_VERSIONS as readonly string[]).includes(v) ? (v as BrandVersion) : DEFAULT_BRAND_VERSION;
}

/**
 * The name shown to people. `storeName` from the settings wins when an admin typed one; the old default
 * "SmartWear" (or nothing) follows the brand version, so switching versions also switches the name.
 */
export function resolveBrandName(version: BrandVersion, storeName?: string | null): string {
  const s = storeName?.trim();
  if (!s || s === BRAND_NAMES.atelier || s === BRAND_NAMES.roomofjeans) return BRAND_NAMES[version];
  return s;
}
