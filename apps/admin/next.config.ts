import path from 'node:path';
import type { NextConfig } from 'next';

const API = process.env.API_INTERNAL_URL ?? process.env.NEXT_PUBLIC_API_URL ?? 'http://localhost:4000';

/**
 * M10 §3 — Content-Security-Policy (production only: `next dev` needs eval for fast refresh). The API, media and
 * realtime are same-origin (/api, /realtime via nginx); outside origins are Google Maps, the media CDN / S3
 * (any https image), LiveKit (wss) for calls, Firebase and Sentry. Next's inline bootstrap needs 'unsafe-inline'.
 */
const CSP = [
  "default-src 'self'",
  "script-src 'self' https://apis.google.com 'unsafe-inline' https://accounts.google.com https://maps.googleapis.com https://maps.gstatic.com https://*.gstatic.com https://www.gstatic.com",
  "style-src 'self' https://accounts.google.com 'unsafe-inline' https://fonts.googleapis.com https://accounts.google.com",
  "font-src 'self' data: https://fonts.gstatic.com",
  "img-src 'self' data: blob: https:",
  "media-src 'self' blob: https:",
  "connect-src 'self' https: wss:",
  "worker-src 'self' blob:",
  "frame-src 'self' https://docs.google.com https://drive.google.com https://accounts.google.com https://www.google.com https://*.google.com",
  "object-src 'none'",
  "base-uri 'self'",
  "form-action 'self'",
  "FRAME_ANCESTORS",
  'upgrade-insecure-requests',
].join('; ');
const prod = process.env.NODE_ENV === 'production';

const config: NextConfig = {
  reactCompiler: true,
  poweredByHeader: false,
  output: 'standalone',
  // Monorepo root, so the standalone server lands at .next/standalone/apps/admin/server.js (infra/systemd expects it).
  outputFileTracingRoot: path.join(__dirname, '../..'),
  transpilePackages: ['@smartwear/shared', '@smartwear/design-tokens', '@smartwear/brand'],
  // Same-origin API: the browser talks to /api/* and Next forwards to Django, so the httpOnly
  // admin cookie is first-party and no CORS preflights are needed.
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
          { key: 'X-Frame-Options', value: 'DENY' },
          { key: 'X-Content-Type-Options', value: 'nosniff' },
          { key: 'Referrer-Policy', value: 'strict-origin-when-cross-origin' },
          { key: 'Permissions-Policy', value: 'camera=(self), microphone=(self), geolocation=(self)' },
          { key: 'Cross-Origin-Opener-Policy', value: 'same-origin' },
          ...(prod ? [{ key: 'Content-Security-Policy', value: CSP.replace('FRAME_ANCESTORS', "frame-ancestors 'none'") }] : []),
        ],
      },
    ];
  },
};

export default config;
