import type { MetadataRoute } from 'next';
import { rojWeb } from '@smartwear/brand';
import { getServerBrand } from '@/lib/brand-server';

export const revalidate = 60;

/** PWA manifest that follows the brand version (installed launches get a native-like black splash). */
export default async function manifest(): Promise<MetadataRoute.Manifest> {
  const brand = await getServerBrand();
  const base = { description: 'Editorial fashion and beauty, delivered to your door.', start_url: '/', scope: '/', display: 'standalone' as const, orientation: 'portrait' as const };
  if (brand.version === 'roomofjeans')
    return {
      ...base,
      name: brand.name,
      short_name: brand.name,
      background_color: '#000000',
      theme_color: '#000000',
      icons: [
        { src: rojWeb.icon192, sizes: '192x192', type: 'image/png', purpose: 'any' },
        { src: rojWeb.icon512, sizes: '512x512', type: 'image/png', purpose: 'any' },
        { src: rojWeb.maskable512, sizes: '512x512', type: 'image/png', purpose: 'maskable' },
        { src: rojWeb.appleTouchIcon, sizes: '180x180', type: 'image/png' },
      ],
    };
  return {
    ...base,
    name: `${brand.name} — Fashion & beauty, delivered`,
    short_name: brand.name,
    background_color: '#FAF8F4',
    theme_color: '#FAF8F4',
    icons: [
      { src: '/favicon-32.png', sizes: '32x32', type: 'image/png' },
      { src: '/apple-touch-icon.png', sizes: '180x180', type: 'image/png' },
      { src: '/icon-512.png', sizes: '512x512', type: 'image/png', purpose: 'any' },
      { src: '/icon-512.png', sizes: '512x512', type: 'image/png', purpose: 'maskable' },
    ],
  };
}
