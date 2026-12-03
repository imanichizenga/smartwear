'use client';

import { createContext } from 'react';
import { BRAND_NAMES, DEFAULT_BRAND_VERSION } from '@smartwear/brand';

/** Resolved brand name for `{{brand}}` in messages (BrandProvider supplies it; useT reads it). */
export const BrandNameCtx = createContext<string>(BRAND_NAMES[DEFAULT_BRAND_VERSION]);
