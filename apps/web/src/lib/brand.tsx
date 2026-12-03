'use client';

import { createContext, useContext, useMemo, type ReactNode } from 'react';
import { rojLoaderVariant, rojWeb } from '@smartwear/brand';
import { brandSeedFrom, DEFAULT_BRAND_SEED, type BrandSeed } from './brand-seed';
import { BrandNameCtx } from './brand-name';
import { setBrandName } from './i18n';
import { obj } from './json';
import { useConfig } from './hooks';

export interface Brand extends BrandSeed {
  isRoj: boolean;
  /** Static logo: the sticker for boxes > 40 px, the mark-only tile at ≤ 40 px. */
  logo: (px: number) => string;
  introSrc: string;
  /** Loader file for a CSS size (picked at 2× DPR); the same URL everywhere so the browser decodes it once. */
  loaderSrc: (cssPx: number) => string;
  /** Static gold mark (reduced-motion loader). */
  markSrc: string;
}

export type { BrandSeed };
const Ctx = createContext<BrandSeed>(DEFAULT_BRAND_SEED);

function build(seed: BrandSeed): Brand {
  return {
    ...seed,
    isRoj: seed.version === 'roomofjeans',
    logo: (px) => seed.media.logo ?? (px <= 40 ? rojWeb.markTile(px <= 32 ? 64 : 128) : rojWeb.logo(px <= 64 ? 128 : px <= 128 ? 256 : 512)),
    introSrc: seed.media.intro ?? rojWeb.intro(384),
    loaderSrc: (px) => seed.media.loader ?? rojWeb.loader(rojLoaderVariant(px)),
    markSrc: rojWeb.mark(64),
  };
}

/**
 * The one place the brand version is resolved. The server's seed renders the first HTML (no flash); once the live
 * config has been fetched in this tab, a version an admin just switched to applies without a reload.
 */
export function BrandProvider({ seed, children }: { seed: BrandSeed; children: ReactNode }) {
  const cfg = useConfig();
  const live = cfg.dataUpdatedAt > 0 ? obj(cfg.data, 'branding') : undefined;
  const liveSeed = live ? brandSeedFrom(live) : null;
  const value = liveSeed && (liveSeed.version !== seed.version || liveSeed.name !== seed.name || liveSeed.media.loader !== seed.media.loader || liveSeed.media.logo !== seed.media.logo) ? liveSeed : seed;
  setBrandName(value.name); // for translate() calls made outside components
  return (
    <Ctx.Provider value={value}>
      <BrandNameCtx.Provider value={value.name}>{children}</BrandNameCtx.Provider>
    </Ctx.Provider>
  );
}

export function useBrand(): Brand {
  const seed = useContext(Ctx);
  return useMemo(() => build(seed), [seed]);
}
