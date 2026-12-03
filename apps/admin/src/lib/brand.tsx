'use client';

import { createContext, useContext, useMemo, type ReactNode } from 'react';
import { BRAND_NAMES, DEFAULT_BRAND_VERSION, rojLoaderVariant, rojWeb, type BrandVersion } from '@smartwear/brand';

/** Brand for the admin, resolved on the server from `GET /v1/config/public` (lib/brand-server.ts). */
export interface BrandSeed {
  version: BrandVersion;
  name: string;
  media: { intro: string | null; loader: string | null; logo: string | null };
}

export const DEFAULT_BRAND_SEED: BrandSeed = { version: DEFAULT_BRAND_VERSION, name: BRAND_NAMES[DEFAULT_BRAND_VERSION], media: { intro: null, loader: null, logo: null } };

export interface Brand extends BrandSeed {
  isRoj: boolean;
  logo: (px: number) => string;
  introSrc: string;
  loaderSrc: (cssPx: number) => string;
  markSrc: string;
}

const Ctx = createContext<BrandSeed>(DEFAULT_BRAND_SEED);

/**
 * The only place the admin decides which brand to draw. Nest one with a fixed seed to preview a version
 * (Settings → Business & branding shows both side by side).
 */
export function BrandProvider({ seed, children }: { seed: BrandSeed; children: ReactNode }) {
  return <Ctx.Provider value={seed}>{children}</Ctx.Provider>;
}

export function useBrand(): Brand {
  const seed = useContext(Ctx);
  return useMemo(
    () => ({
      ...seed,
      isRoj: seed.version === 'roomofjeans',
      logo: (px: number) => seed.media.logo ?? (px <= 40 ? rojWeb.markTile(px <= 32 ? 64 : 128) : rojWeb.logo(px <= 64 ? 128 : px <= 128 ? 256 : 512)),
      introSrc: seed.media.intro ?? rojWeb.intro(384),
      loaderSrc: (px: number) => seed.media.loader ?? rojWeb.loader(rojLoaderVariant(px)),
      markSrc: rojWeb.mark(64),
    }),
    [seed],
  );
}
