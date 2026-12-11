'use client';

import { SubPage } from '@/components/profile/kit';
import { SwButton } from '@/components/ui/button';
import { Ic, Icon } from '@/components/ui/icons';
import { Reveal } from '@/components/ui/kit';
import { useConfig, useT } from '@/lib/hooks';
import { obj, str } from '@/lib/json';

/** Same default as the server's RiderApp settings, so the button works before Admin fills the store links in. */
const PLAY_DEFAULT = 'https://play.google.com/store/apps/details?id=tz.co.roomofjeans.rider';

/**
 * `/rider` (the URL is kept for old links and pushes): Rider Mode moved to the Room Of Jeans Rider app, so this page
 * points riders to it. Store links come from Admin → Settings → Rider app.
 */
export function GetRiderAppScreen() {
  const t = useT();
  const cfg = obj(useConfig().data ?? {}, 'riderApp') ?? {};
  const play = str(cfg, 'playStoreUrl').trim() || PLAY_DEFAULT;
  const ios = str(cfg, 'appStoreUrl').trim();
  const open = (url: string) => () => window.open(url, '_blank', 'noopener,noreferrer');
  const points = [
    [Ic.package, 'rapp.promo.point1'],
    [Ic.map, 'rapp.promo.point2'],
    [Ic.wallet, 'rapp.promo.point3'],
  ] as const;
  return (
    <SubPage title="" back="/profile">
      <div className="pb-10 md:pt-4">
        <Reveal>
          <img src="/brand/rider-app-icon.png" alt={t('rapp.name')} width={112} height={112} className="rounded-[26px] shadow-[0_0_36px_2px_color-mix(in_srgb,var(--sw-accent)_35%,transparent)]" />
        </Reveal>
        <Reveal index={1}>
          <h1 className="t-display-l mt-8">{t('rapp.promo.title')}</h1>
        </Reveal>
        <Reveal index={2}>
          <p className="t-body-m mt-3 text-muted">{t('rapp.promo.body')}</p>
        </Reveal>
        <ul className="mt-6 space-y-3">
          {points.map(([icon, k], i) => (
            <Reveal key={k} index={3 + i} as="li" className="flex items-center gap-3">
              <span className="grid size-9 shrink-0 place-items-center rounded-full bg-accent-soft text-accent">
                <Icon icon={icon} size={16} />
              </span>
              <span className="t-body-m">{t(k)}</span>
            </Reveal>
          ))}
        </ul>
        <div className="mt-8 space-y-2">
          <SwButton label={t('rapp.promo.play')} icon={Ic.download} variant="premium" large expand onPress={open(play)} />
          {ios ? (
            <SwButton label={t('rapp.promo.ios')} icon={Ic.download} variant="secondary" large expand onPress={open(ios)} />
          ) : (
            <p className="t-caption text-center text-muted">{t('rapp.promo.soon')}</p>
          )}
        </div>
      </div>
    </SubPage>
  );
}
