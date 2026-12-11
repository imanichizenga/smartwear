import { defineConfig } from 'vitest/config';

// Unit tests live next to the code (src/**/*.test.ts[x]). e2e/*.spec.ts are Playwright specs: `npx playwright test`.
export default defineConfig({
  test: { include: ['src/**/*.test.{ts,tsx}'], exclude: ['e2e/**', 'node_modules/**', '.next/**'] },
});
