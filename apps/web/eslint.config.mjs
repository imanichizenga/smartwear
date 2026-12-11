import next from 'eslint-config-next';

const config = [
  ...next,
  {
    ignores: ['.next/**', 'src/app/styles/tokens.css', 'next-env.d.ts', 'postcss.config.mjs'],
  },
  {
    // Lint arrived on web with the Room Of Jeans work. The React Compiler advisories below flag code that predates
    // it; they stay visible as warnings until those screens are revisited, instead of failing every build.
    // Ratchet: package.json lints with --max-warnings 26 (37 on 2026-12-11; lowered as screens are touched), so a new warning fails CI.
    // Lower the number whenever a screen is cleaned up.
    rules: {
      'react-hooks/refs': 'warn',
      'react-hooks/set-state-in-effect': 'warn',
      'react-hooks/purity': 'warn',
      // Images come pre-sized from the media pipeline (next.config images.unoptimized); SwImage renders <img>.
      '@next/next/no-img-element': 'off',
    },
  },
  {
    files: ['src/**/*.tsx', 'src/**/*.ts'],
    ignores: ['src/components/ui/nav-link.tsx', 'src/components/ui/plink.tsx'],
    rules: {
      // Navigation must show the brand loader while pending → NavLink / PLink, never raw next/link.
      'no-restricted-imports': ['error', { paths: [{ name: 'next/link', message: 'Use <NavLink> (components/ui/nav-link) or <PLink>: they show the brand loader while the route loads.' }] }],
    },
  },
];
export default config;
