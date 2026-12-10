import type { NextConfig } from 'next';

const API = process.env.API_INTERNAL_URL ?? 'http://127.0.0.1:8030';

const config: NextConfig = {
  poweredByHeader: false,
  output: 'standalone',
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
          { key: 'Permissions-Policy', value: 'camera=(self), microphone=(), geolocation=(self)' },
          { key: 'X-Frame-Options', value: 'SAMEORIGIN' },
        ],
      },
    ];
  },
};

export default config;
