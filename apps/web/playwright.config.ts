import { defineConfig } from '@playwright/test';

/** Customer web end-to-end. Runs against WEB_URL (default http://localhost:3001) with the API it is pointed at. */
export default defineConfig({
  testDir: './e2e',
  testMatch: /.*\.spec\.ts/,
  timeout: 60_000,
  retries: process.env.CI ? 1 : 0,
  use: { baseURL: process.env.WEB_URL ?? 'http://localhost:3001', trace: 'retain-on-failure' },
  reporter: [['list']],
});
