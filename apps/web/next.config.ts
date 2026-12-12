import path from 'node:path';
import type { NextConfig } from 'next';

const API = process.env.API_INTERNAL_URL ?? 'http://127.0.0.1:8030';

/**
 * M10 §3 — Content-Security-Policy (production only: `next dev` needs eval for fast refresh). The API, media and
 * realtime are same-origin (/api, /realtime via nginx); outside origins are Google Maps, the media CDN / S3
 * (any https image), LiveKit (wss) for calls, Firebase and Sentry. Next's inline bootstrap needs 'unsafe-inline'.
 */
const CSP = [
  "default-src 'self'",
  "script-src 'self' 'unsafe-inline' https://accounts.google.com https://maps.googleapis.com https://maps.gstatic.com https://*.gstatic.com https://www.gstatic.com",
  "style-src 'self' 'unsafe-inline' https://fonts.googleapis.com https://accounts.google.com",
  "font-src 'self' data: https://fonts.gstatic.com",
  "img-src 'self' data: blob: https:",
  "media-src 'self' blob: https:",
  "connect-src 'self' https: wss:",
  "worker-src 'self' blob:",
  "frame-src 'self' https://accounts.google.com https://www.google.com https://*.google.com",
  "object-src 'none'",
  "base-uri 'self'",
  "form-action 'self'",
  "FRAME_ANCESTORS",
  'upgrade-insecure-requests',
].join('; ');
const prod = process.env.NODE_ENV === 'production';

const config: NextConfig = {
  poweredByHeader: false,
  output: 'standalone',
  // Monorepo root, so the standalone server lands at .next/standalone/apps/web/server.js (infra/systemd expects it).
  outputFileTracingRoot: path.join(__dirname, '../..'),
  reactStrictMode: true,
  transpilePackages: ['@smartwear/shared', '@smartwear/design-tokens', '@smartwear/brand'],
  // `next dev` can't proxy WebSocket upgrades: in development the socket goes straight to the API's port.
  env: { SW_DEV_API_PORT: process.env.NODE_ENV === 'development' ? new URL(API).port || '80' : '' },
  // Images come pre-sized from the media pipeline (WebP/AVIF renditions + ThumbHash), so Next's optimiser is off.
  images: { unoptimized: true },
  // Tabs behave like the app's indexed stack: a page visited (or prefetched) in the last few minutes is reused by the
  // client router instead of a server round trip on every tap. Without this every return to Home re-rendered the
  // page on the server (0.8–4.7 s on phones), the tap looked dead and a second tap raced the first. Data stays
  // fresh regardless: every screen reads through React Query, which refetches stale data on mount.
  experimental: { staleTimes: { dynamic: 300, static: 300 } },
  // Same-origin API. In production nginx forwards /api and /realtime straight to Django; these rewrites make
  // `next start` / `next dev` behave the same way.
  async rewrites() {
    return [
      { source: '/api/:path*', destination: `${API}/:path*` },
      { source: '/realtime/:path*', destination: `${API}/realtime/:path*` },
    ];
  },
  async headers() {
    return [
      {
        source: '/:path*',
        headers: [
          { key: 'X-Content-Type-Options', value: 'nosniff' },
          { key: 'Referrer-Policy', value: 'strict-origin-when-cross-origin' },
          // Microphone: shoppers answer in-app calls from their rider in the browser.
          { key: 'Permissions-Policy', value: 'camera=(self), microphone=(self), geolocation=(self)' },
          { key: 'X-Frame-Options', value: 'SAMEORIGIN' },
          { key: 'Cross-Origin-Opener-Policy', value: 'same-origin' },
          ...(prod ? [{ key: 'Content-Security-Policy', value: CSP.replace('FRAME_ANCESTORS', "frame-ancestors 'self'") }] : []),
        ],
      },
    ];
  },
};

export default config;
