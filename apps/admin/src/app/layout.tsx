import type { Metadata, Viewport } from 'next';
import { cookies, headers } from 'next/headers';
import { Fraunces, Manrope } from 'next/font/google';
import { preload } from 'react-dom';
import { rojWeb } from '@smartwear/brand';
import { BootSplash } from '@/components/brand/BootSplash';
import { getServerBrand } from '@/lib/brand-server';
import { Providers } from './providers';
import './globals.css';

const display = Fraunces({ subsets: ['latin'], variable: '--sw-font-display', axes: ['opsz', 'SOFT'], display: 'swap' });
const sans = Manrope({ subsets: ['latin'], variable: '--sw-font-sans', display: 'swap' });

/** Title and icons follow Admin → Settings → Brand version. */
export async function generateMetadata(): Promise<Metadata> {
  const brand = await getServerBrand();
  const roj = brand.version === 'roomofjeans';
  return {
    title: { default: `${brand.name} Admin`, template: `%s · ${brand.name} Admin` },
    description: `Run the ${brand.name} fashion & beauty store.`,
    robots: { index: false, follow: false },
    icons: roj
      ? { icon: [{ url: rojWeb.favicon32, sizes: '32x32', type: 'image/png' }, { url: rojWeb.icon192, sizes: '192x192', type: 'image/png' }], apple: rojWeb.appleTouchIcon }
      : { icon: [{ url: '/brand/atelier/icon.svg', type: 'image/svg+xml' }], apple: '/brand/atelier/apple-icon.png' },
  };
}

export const viewport: Viewport = {
  themeColor: [
    { media: '(prefers-color-scheme: light)', color: '#FAF8F4' },
    { media: '(prefers-color-scheme: dark)', color: '#0E0E10' },
  ],
};

export default async function RootLayout({ children }: { children: React.ReactNode }) {
  const theme = (await cookies()).get('sw_theme')?.value;
  const brand = await getServerBrand();
  const roj = brand.version === 'roomofjeans';
  // Once per browser session (sign-in or the first dashboard load); never for automated browsers.
  const splash = roj && !/headless|bot|lighthouse/i.test((await headers()).get('user-agent') ?? '');
  if (roj) preload(brand.media.loader ?? rojWeb.loader(48), { as: 'image', fetchPriority: 'low' });
  return (
    <html lang="en" data-theme={theme === 'light' || theme === 'dark' ? theme : undefined} className={`${display.variable} ${sans.variable}`} suppressHydrationWarning>
      <body>
        {splash && <BootSplash introSrc={brand.media.intro ?? undefined} />}
        <Providers brand={brand}>{children}</Providers>
      </body>
    </html>
  );
}
