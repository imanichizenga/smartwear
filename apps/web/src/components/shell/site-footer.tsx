'use client';

import { NavLink } from '@/components/ui/nav-link';
import { useT } from '@/lib/hooks';

const YEAR = new Date().getFullYear();

/** Quiet footer: the legal pages (required to be one tap away) and the copyright line. */
export function SiteFooter({ className = '' }: { className?: string }) {
  const t = useT();
  const links: [string, string][] = [
    ['/legal/terms', t('legal.terms')],
    ['/legal/privacy', t('legal.privacy')],
    ['/legal/delivery-returns', t('legal.deliveryReturns')],
    ['/legal/cookies', t('legal.cookies')],
    ['/account/delete', t('legal.deleteAccount')],
  ];
  return (
    <footer className={`no-print sw-container border-t border-hairline px-5 py-8 ${className}`} data-testid="site-footer">
      <nav aria-label={t('legal.title')} className="flex flex-wrap gap-x-5 gap-y-2">
        {links.map(([href, label]) => (
          <NavLink key={href} href={href} className="t-body-s text-muted hover:text-ink">
            {label}
          </NavLink>
        ))}
      </nav>
      <p className="t-caption mt-4 text-subtle">{t('footer.rights', { year: YEAR })}</p>
    </footer>
  );
}
