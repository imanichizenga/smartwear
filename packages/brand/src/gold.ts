/**
 * Room Of Jeans gold, sampled from the logo (docs/brands_media). Do not invent another gold.
 * The wordmark ramps sweep across the letters; the darkest stop of `deep` keeps ≥ 4.5:1 on ivory.
 */
export const GOLD = {
  shadow: '#8A6424',
  g2: '#A07731',
  g3: '#B68A39',
  mid: '#BD9447',
  g5: '#C79F52',
  highlight: '#DBB562',
  glint: '#F3D88A',
  /** Deepest stop of the light-surface ramp (darker than the logo's shadow, for contrast on ivory). */
  ink: '#7A5A1E',
  black: '#000000',
  white: '#FFFFFF',
} as const;

/** On dark surfaces and over photography. */
export const GOLD_RAMP_BRIGHT = [GOLD.g3, GOLD.highlight, GOLD.glint, GOLD.highlight, GOLD.g3] as const;
/** On light ivory surfaces. */
export const GOLD_RAMP_DEEP = [GOLD.ink, GOLD.g2, GOLD.g5, GOLD.g2, GOLD.ink] as const;

/** One full sweep of the moving-gold wordmark (linear, seamless). */
export const WORDMARK_SWEEP_MS = 3500;
