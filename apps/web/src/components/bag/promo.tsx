'use client';

import { useEffect, useState } from 'react';
import { useQueryClient } from '@tanstack/react-query';
import { usePathname, useRouter, useSearchParams } from 'next/navigation';
import { ALoader } from '@/components/ui/aloader';
import { SwButton } from '@/components/ui/button';
import { Ic, Icon } from '@/components/ui/icons';
import { TextField } from '@/components/ui/kit';
import { toast } from '@/components/ui/overlay';
import { errorMessage } from '@/lib/api';
import { cartApi, useConfig, useT } from '@/lib/hooks';
import { obj, str, strN, type Json } from '@/lib/json';
import { formatMoney } from '@/lib/money';
import { useSession } from '@/lib/session';

export type PromoEntry = 'hidden' | 'bag' | 'checkout';

/** Where a shopper can type a promo code (`checkout.promoCodeEntry`; default: nowhere — codes arrive by link). */
export function usePromoEntry(): PromoEntry {
  const v = str(obj(useConfig().data, 'checkout'), 'promoCodeEntry', 'hidden');
  return v === 'bag' || v === 'checkout' ? v : 'hidden';
}

/** The promo the cart carries, when the server accepted it. */
export function appliedPromo(cart: Json | null | undefined): Json | null {
  const p = obj(cart, 'promo');
  return p && p.ok !== false && str(p, 'code') ? p : null;
}

const PENDING_KEY = 'sw.pendingPromo';
/** Codes a link already applied in this tab (the Bag re-renders; a link applies once). */
const linked = new Set<string>();

/**
 * Promo links: `/bag?promo=CODE` (push, SMS, a share) applies the code through the normal promo API, says
 * "Code applied", and drops the parameter from the address. A signed-out visitor's code waits until they sign in.
 */
export function usePromoLink() {
  const t = useT();
  const params = useSearchParams();
  const router = useRouter();
  const pathname = usePathname();
  const { signedIn, ready } = useSession();
  const fromUrl = (params.get('promo') ?? '').trim().toUpperCase();
  useEffect(() => {
    if (!ready) return;
    let code = fromUrl;
    try {
      if (!signedIn) {
        if (code) sessionStorage.setItem(PENDING_KEY, code);
        return;
      }
      code ||= sessionStorage.getItem(PENDING_KEY) ?? '';
      sessionStorage.removeItem(PENDING_KEY);
    } catch {
      /* private mode */
    }
    if (fromUrl) {
      const rest = new URLSearchParams(params.toString());
      rest.delete('promo');
      router.replace(rest.size ? `${pathname}?${rest}` : pathname, { scroll: false });
    }
    if (!code || linked.has(code)) return;
    linked.add(code);
    cartApi
      .applyPromo(code)
      .then((c) => {
        const p = obj(c, 'promo');
        if (p && p.ok === false) toast(strN(p, 'message') ?? t('common.error.body'), { error: true });
        else toast(t('bag.promo.applied'), { icon: Ic.tag });
      })
      .catch((e) => {
        linked.delete(code);
        toast(errorMessage(e, t), { error: true });
      });
  }, [fromUrl, ready, signedIn, params, pathname, router, t]);
}

/** Summary line for an applied promo: "Promo WELCOME10   −TZS 5,000  ×". The × removes it. */
export function PromoLine({ promo, discount, currency, onChanged }: { promo: Json; discount: number; currency: string; onChanged?: () => void }) {
  const t = useT();
  const [busy, setBusy] = useState(false);
  const code = str(promo, 'code');
  const remove = async () => {
    if (busy) return;
    setBusy(true);
    try {
      await cartApi.removePromo();
      onChanged?.();
    } catch (e) {
      toast(errorMessage(e, t), { error: true });
    } finally {
      setBusy(false);
    }
  };
  return (
    <div className="flex items-center py-0.5" data-promo-applied>
      <Icon icon={Ic.tag} size={14} className="mr-1 shrink-0 text-success" />
      <span className="t-body-s min-w-0 flex-1 truncate text-muted">{t('bag.promo.line', { code })}</span>
      {discount > 0 && <span className="t-body-s text-success">−{formatMoney(discount, currency)}</span>}
      <button type="button" aria-label={t('bag.promo.remove', { code })} onClick={() => void remove()} disabled={busy} className="-my-1 -mr-2 ml-1 flex size-8 items-center justify-center text-muted hover:text-ink">
        {busy ? <ALoader size="xs" /> : <Icon icon={Ic.x} size={14} />}
      </button>
    </div>
  );
}

/** The code box: field + Apply. Errors belong to the code that was tried; editing clears them. */
export function PromoField({ onApplied, autoFocus }: { onApplied?: () => void; autoFocus?: boolean }) {
  const t = useT();
  const [code, setCode] = useState('');
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const apply = async () => {
    if (busy || !code.trim()) return;
    setBusy(true);
    try {
      const c = await cartApi.applyPromo(code.trim());
      const p = obj(c, 'promo');
      if (p && p.ok === false) setError(strN(p, 'message') ?? t('common.error.body'));
      else {
        setError(null);
        onApplied?.();
      }
    } catch (e) {
      setError(errorMessage(e, t));
    } finally {
      setBusy(false);
    }
  };
  return (
    <form
      className="flex items-start gap-2"
      data-promo-field
      onSubmit={(e) => {
        e.preventDefault();
        void apply();
      }}
    >
      <TextField
        className="flex-1"
        value={code}
        onChange={(e) => {
          setCode(e.target.value);
          setError(null);
        }}
        placeholder={t('bag.promo')}
        leadingIcon={Ic.tag}
        error={error}
        enterKeyHint="done"
        autoCapitalize="characters"
        autoFocus={autoFocus}
      />
      <SwButton label={t('bag.promo.apply')} variant="secondary" pending={busy} onPress={busy ? null : apply} className="!h-[52px]" />
    </form>
  );
}

/** Checkout mode: a quiet "Have a code?" link that expands to the code box; applying re-prices the quote. */
export function CheckoutPromo() {
  const t = useT();
  const qc = useQueryClient();
  const [open, setOpen] = useState(false);
  if (!open)
    return (
      <button type="button" onClick={() => setOpen(true)} className="t-body-s mt-2 min-h-11 text-ink underline decoration-hairline underline-offset-4" data-promo-have-code>
        {t('checkout.promo.have')}
      </button>
    );
  return (
    <div className="mt-3" style={{ animation: 'sw-fade-in 150ms both' }}>
      <PromoField autoFocus onApplied={() => void qc.invalidateQueries({ queryKey: ['quote'] })} />
    </div>
  );
}
