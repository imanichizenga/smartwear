import type { Metadata, Viewport } from 'next';
import { cookies, headers } from 'next/headers';
import { Fraunces, Manrope } from 'next/font/google';
import { preload } from 'react-dom';
import { rojWeb } from '@smartwear/brand';
import { BootSplash } from '@/components/brand/boot-splash';
import { getServerBrand } from '@/lib/brand-server';
import { Providers } from './providers';
import './globals.css';

const display = Fraunces({ subsets: ['latin'], weight: ['300', '400', '500', '600'], style: ['normal', 'italic'], variable: '--font-fraunces', display: 'swap' });
const sans = Manrope({ subsets: ['latin'], weight: ['400', '500', '600', '700'], variable: '--font-manrope', display: 'swap' });

/** Title, icons and site name follow Admin → Settings → Brand version (`useBrand()` on the client). */
export async function generateMetadata(): Promise<Metadata> {
  const brand = await getServerBrand();
  const name = brand.name;
  const roj = brand.version === 'roomofjeans';
  return {
    metadataBase: new URL(process.env.NEXT_PUBLIC_SITE_URL ?? 'https://smartwear.co.tz'),
    title: { default: `${name} — Fashion & beauty, delivered`, template: `%s · ${name}` },
    description: 'Editorial fashion and beauty, delivered to your door across Tanzania.',
    applicationName: name,
    manifest: '/manifest.webmanifest',
    icons: roj
      ? { icon: [{ url: rojWeb.favicon32, sizes: '32x32', type: 'image/png' }, { url: rojWeb.icon192, sizes: '192x192', type: 'image/png' }], apple: rojWeb.appleTouchIcon }
      : { icon: [{ url: '/favicon.svg', type: 'image/svg+xml' }, { url: '/favicon-32.png', sizes: '32x32' }], apple: '/apple-touch-icon.png' },
    appleWebApp: { capable: true, title: name, statusBarStyle: roj ? 'black' : 'default' },
    openGraph: { type: 'website', siteName: name, title: `${name} — Fashion & beauty, delivered`, description: 'Editorial fashion and beauty, delivered to your door.' },
    formatDetection: { telephone: false },
  };
}

export const viewport: Viewport = {
  width: 'device-width',
  initialScale: 1,
  viewportFit: 'cover',
  themeColor: [
    { media: '(prefers-color-scheme: light)', color: '#FAF8F4' },
    { media: '(prefers-color-scheme: dark)', color: '#0E0E10' },
  ],
};

/** Applies the saved theme before first paint (no light→dark flash). */
const themeScript = `try{var t=localStorage.getItem('sw.theme');if(t==='light'||t==='dark')document.documentElement.setAttribute('data-theme',t);var l=localStorage.getItem('sw.locale');if(l==='sw'||l==='en')document.documentElement.lang=l}catch(e){}`;

/** Crawlers and link-preview fetchers get the page without the boot splash. */
const BOT = /bot|crawl|spider|slurp|facebookexternalhit|whatsapp|telegram|twitterbot|linkedin|embedly|preview|lighthouse|pagespeed|headless/i;

const noWebkitViewTransitions = `try{var u=navigator.userAgent;if(/iPhone|iPad|iPod|CriOS|FxiOS|EdgiOS/.test(u)||(/AppleWebKit/.test(u)&&!/Chrome|Chromium|Edg|OPR|Android/.test(u))){delete Document.prototype.startViewTransition;document.startViewTransition=undefined}}catch(e){}`;

export default async function RootLayout({ children }: { children: React.ReactNode }) {
  const theme = (await cookies()).get('sw_theme')?.value;
  const brand = await getServerBrand();
  const roj = brand.version === 'roomofjeans';
  const splash = roj && !BOT.test((await headers()).get('user-agent') ?? '');
  if (roj) {
    // The first tap must never show an empty loader slot.
    preload(brand.media.loader ?? rojWeb.loader(48), { as: 'image', fetchPriority: 'low' });
    if (splash && !brand.media.intro) preload(rojWeb.intro(384), { as: 'image', fetchPriority: 'high', imageSrcSet: `${rojWeb.intro(256)} 256w, ${rojWeb.intro(384)} 384w, ${rojWeb.intro(512)} 512w`, imageSizes: '240px' });
  }
  return (
    <html lang="en" data-theme={theme === 'light' || theme === 'dark' ? theme : undefined} className={`${display.variable} ${sans.variable}`} suppressHydrationWarning>
      <head>
        <script dangerouslySetInnerHTML={{ __html: themeScript }} />
        {/* WebKit (Safari, and every iOS browser) crashes the tab when View Transitions are interrupted by quick
            navigations (reproduced with Playwright WebKit). Turn them off there before React loads: pages then
            switch without the product-photo morph; tab switches keep their CSS fade (TabFade). */}
        <script dangerouslySetInnerHTML={{ __html: noWebkitViewTransitions }} />
      </head>
      <body>
        {splash && <BootSplash introSrc={brand.media.intro ?? undefined} />}
        <Providers brand={brand}>{children}</Providers>
      </body>
    </html>
  );
}
