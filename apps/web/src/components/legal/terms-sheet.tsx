'use client';

import { useEffect, useRef } from 'react';
import { usePathname } from 'next/navigation';
import { useQuery } from '@tanstack/react-query';
import { SwButton } from '@/components/ui/button';
import { Ic, Icon } from '@/components/ui/icons';
import { openSheet } from '@/components/ui/overlay';
import { NavLink } from '@/components/ui/nav-link';
import { api } from '@/lib/api';
import { useT } from '@/lib/hooks';
import { queryClient, usePrefs, useSession } from '@/lib/session';

type Pending = { key: string; slug: string; title: string; version: number; reason: 'new' | 'updated' };

/**
 * "We've updated our terms" (M10 §2): when Room Of Jeans publishes a new version of the Terms or the Privacy Policy,
 * a calm sheet on the next visit lists what changed with links, and "Agree" records it. "Later" asks again next visit.
 * Never over the legal pages themselves, the sign-in flow or checkout's payment step.
 */
export function TermsSheetHost() {
  const { signedIn } = useSession();
  const { locale } = usePrefs();
  const path = usePathname();
  const shown = useRef(false);
  const q = useQuery({
    queryKey: ['me', 'legal', locale],
    enabled: signedIn,
    staleTime: 10 * 60_000,
    queryFn: () => api.get<{ pending: Pending[] }>(`/me/legal?app=web&locale=${locale}`),
  });
  const quiet = path.startsWith('/legal') || path.startsWith('/auth') || path.startsWith('/account') || path.startsWith('/welcome') || path.startsWith('/checkout');
  const data = q.data;
  useEffect(() => {
    const pending = data?.pending ?? [];
    if (shown.current || quiet || !pending.length) return;
    shown.current = true;
    void openSheet<boolean>((close) => <TermsSheet items={pending} onDone={close} />);
  }, [data, quiet]);
  return null;
}

function TermsSheet({ items, onDone }: { items: Pending[]; onDone: (v?: boolean) => void }) {
  const t = useT();
  const { locale } = usePrefs();
  const updated = items.some((i) => i.reason === 'updated');
  const agree = async () => {
    await api.post('/me/legal', { app: 'web', documents: items.map((i) => i.key) });
    void queryClient.invalidateQueries({ queryKey: ['me', 'legal'] });
    onDone(true);
  };
  return (
    <div className="px-6 pb-6 pt-2" data-testid="terms-sheet">
      <span className="flex size-11 items-center justify-center rounded-full bg-accent-soft text-ink">
        <Icon icon={Ic.fileText} size={20} />
      </span>
      <p className="t-display-s mt-4">{t(updated ? 'legal.updated.title' : 'legal.new.title')}</p>
      <p className="t-body-m mt-2 text-muted">{t(updated ? 'legal.updated.body' : 'legal.new.body')}</p>
      <ul className="mt-5 divide-y divide-hairline rounded-md border border-hairline">
        {items.map((i) => (
          <li key={i.key}>
            <NavLink href={`/legal/${i.slug}${locale === 'sw' ? '?lang=sw' : ''}`} target="_blank" className="flex items-center justify-between gap-3 px-4 py-3.5">
              <span className="t-title-s">{i.title}</span>
              <Icon icon={Ic.chevronRight} size={18} className="text-subtle" />
            </NavLink>
          </li>
        ))}
      </ul>
      <div className="mt-6 grid gap-2">
        <SwButton label={t('legal.agree')} large expand onPress={agree} />
        <SwButton label={t('legal.later')} variant="ghost" expand onPress={() => onDone(false)} />
      </div>
    </div>
  );
}
