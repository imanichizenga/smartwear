'use client';

import { useEffect } from 'react';
import { usePathname, useRouter, useSearchParams } from 'next/navigation';
import { usePrefs } from '@/lib/session';
import { AppBar } from '@/components/shell/app-shell';
import { useBack } from '@/lib/nav';

/**
 * Legal pages are server-rendered per language (`?lang=sw`), so both versions are indexable. A reader whose app
 * language is Swahili lands on the Swahili version; the switch moves between the two.
 */
export function LegalLangSwitch({ locale }: { locale: 'en' | 'sw' }) {
  const prefs = usePrefs();
  const router = useRouter();
  const path = usePathname();
  const sp = useSearchParams();
  const explicit = sp.get('lang');
  useEffect(() => {
    if (!explicit && prefs.locale === 'sw' && locale !== 'sw') router.replace(`${path}?lang=sw`, { scroll: false });
  }, [explicit, prefs.locale, locale, path, router]);
  const btn = (l: 'en' | 'sw', label: string) => (
    <button
      type="button"
      aria-pressed={locale === l}
      onClick={() => router.replace(`${path}?lang=${l}`, { scroll: false })}
      className={`t-label-m h-8 rounded-full px-3 ${locale === l ? 'bg-ink text-on-ink' : 'text-muted hover:text-ink'}`}
    >
      {label}
    </button>
  );
  return (
    <div className="no-print inline-flex rounded-full border border-hairline p-0.5" role="group" aria-label="Language">
      {btn('en', 'English')}
      {btn('sw', 'Kiswahili')}
    </div>
  );
}

export function PrintButton({ label }: { label: string }) {
  return (
    <button type="button" onClick={() => window.print()} className="no-print t-label-m h-8 rounded-full px-3 text-muted hover:text-ink">
      {label}
    </button>
  );
}

/** Phones: the pushed page's back arrow (tablet up has the top bar). */
export function LegalAppBar() {
  const back = useBack('/profile');
  return <AppBar onBack={back} title="" className="no-print md:hidden" />;
}
