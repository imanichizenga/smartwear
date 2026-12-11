'use client';

import { useState } from 'react';
import { SwButton } from '@/components/ui/button';
import { Ic, Icon } from '@/components/ui/icons';
import { TextField } from '@/components/ui/kit';
import { OtpInput } from '@/components/ui/otp';
import { LinkedText } from '@/components/legal/legal-links';
import { api, ApiException, errorMessage } from '@/lib/api';
import { int, obj, str } from '@/lib/json';
import { useConfig, useT } from '@/lib/hooks';
import { formatTz } from './auth';
import { LegalAppBar } from '@/components/legal/lang-switch';

type Step = 'phone' | 'code' | 'done';

/**
 * Public /account/delete (M10 §2): the URL for the Play Console "data deletion" form. Phone number → one-time code
 * → the account is deleted exactly as Profile → Delete account does. Says plainly what is deleted and what is kept.
 */
export function DeleteAccountScreen() {
  const t = useT();
  const cfg = useConfig().data;
  const dial = str(obj(cfg, 'auth'), 'defaultDialCode', '+255');
  const len = int(obj(cfg, 'auth'), 'otpLength', 6);
  const [step, setStep] = useState<Step>('phone');
  const [value, setValue] = useState('');
  const [code, setCode] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [result, setResult] = useState<'deleted' | 'requested' | 'none'>('deleted');
  const digits = value.replace(/\D/g, '').replace(/^0/, '');
  const phone = `${dial}${digits}`;

  const send = async () => {
    if (digits.length !== 9) return setError(t('auth.phone.invalid'));
    setBusy(true);
    setError(null);
    try {
      await api.post('/account/delete/request', { phone });
      setStep('code');
    } catch (e) {
      setError(errorMessage(e, t));
    } finally {
      setBusy(false);
    }
  };
  const confirm = async (c = code) => {
    if (c.length < len || busy) return;
    setBusy(true);
    setError(null);
    try {
      const r = await api.post<{ status: 'deleted' | 'requested' | 'none' }>('/account/delete/confirm', { phone, code: c });
      setResult(r.status);
      setStep('done');
    } catch (e) {
      setCode('');
      const k = e instanceof ApiException ? e.code : '';
      setError(k === 'otp_expired' ? t('auth.otp.expired') : k === 'otp_too_many' || k === 'rate_limited' ? t('auth.otp.tooMany') : k === 'active_orders' || k === 'rider_active_job' ? errorMessage(e, t) : e instanceof ApiException && e.isNetwork ? t('common.offlineAction') : t('auth.otp.invalid'));
    } finally {
      setBusy(false);
    }
  };

  return (
    <main className="sw-container px-5 pb-16 md:pt-12">
      <div className="-mx-5 md:hidden">
        <LegalAppBar />
      </div>
      <div className="mx-auto grid max-w-[960px] gap-10 md:grid-cols-[1fr_minmax(0,360px)]">
        <section>
          <p className="t-label-s uppercase tracking-[0.14em] text-subtle">{t('legal.title')}</p>
          <h1 className="t-display-l mt-3">{t('delete.title')}</h1>
          {step !== 'done' && <p className="t-body-m mt-3 text-muted">{t('delete.intro')}</p>}

          {step === 'phone' && (
            <form className="mt-8 max-w-[420px]" onSubmit={(e) => { e.preventDefault(); void send(); }}>
              <TextField
                value={value}
                onChange={(e) => {
                  const raw = e.target.value.replace(/\D/g, '');
                  setValue(formatTz(raw.startsWith('0') ? raw.slice(1) : raw));
                  setError(null);
                }}
                placeholder={t('auth.phone.placeholder')}
                inputMode="tel"
                type="tel"
                autoComplete="tel-national"
                aria-label={t('auth.phone.title')}
                prefix={<span className="t-body-m ml-4 shrink-0 font-semibold">TZ&nbsp;&nbsp;{dial}</span>}
                error={error}
                data-testid="delete-phone"
              />
              <div className="mt-6">
                <SwButton type="submit" label={t('delete.send')} large expand pending={busy} onPress={digits.length === 9 && !busy ? send : null} />
              </div>
            </form>
          )}

          {step === 'code' && (
            <div className="mt-8 max-w-[420px]">
              <p className="t-title-m">{t('delete.codeTitle')}</p>
              <p className="t-body-s mt-1 text-muted">{t('delete.codeSubtitle', { phone })}</p>
              <div className="mt-5">
                <OtpInput value={code} onChange={(v) => { setCode(v); setError(null); }} onComplete={() => {}} length={len} error={!!error} enabled={!busy} />
              </div>
              {error && <p className="t-body-s mt-3 text-danger" role="alert">{error}</p>}
              <p className="t-body-s mt-6 flex items-center gap-2 font-semibold text-danger">
                <Icon icon={Ic.circleAlert} size={16} /> {t('delete.warning')}
              </p>
              <div className="mt-4">
                <SwButton label={t('delete.confirm')} variant="danger" large expand pending={busy} onPress={code.length === len && !busy ? () => confirm() : null} />
              </div>
              <div className="mt-2">
                <SwButton label={t('auth.otp.change')} variant="ghost" expand onPress={busy ? null : () => { setStep('phone'); setCode(''); setError(null); }} />
              </div>
            </div>
          )}

          {step === 'done' && (
            <div className="mt-8 max-w-[480px] rounded-md border border-hairline bg-surface p-6" role="status" data-testid="delete-done">
              <span className="flex size-11 items-center justify-center rounded-full bg-ink text-on-ink">
                <Icon icon={Ic.check} size={22} />
              </span>
              <p className="t-title-l mt-4">{t(result === 'deleted' ? 'delete.doneTitle' : result === 'requested' ? 'delete.riderDoneTitle' : 'delete.title')}</p>
              <p className="t-body-m mt-2 text-muted">{t(result === 'deleted' ? 'delete.doneBody' : result === 'requested' ? 'delete.riderDoneBody' : 'delete.noAccount')}</p>
            </div>
          )}
          {step !== 'done' && <p className="t-body-s mt-8 max-w-[480px] text-muted">{t('delete.inApp')}</p>}
        </section>

        <aside className="grid content-start gap-6 rounded-md border border-hairline bg-surface p-6">
          <div>
            <p className="t-title-s">{t('delete.whatDeleted')}</p>
            <p className="t-body-s mt-2 text-muted">{t('delete.deletedList')}</p>
          </div>
          <div>
            <p className="t-title-s">{t('delete.whatKept')}</p>
            <p className="t-body-s mt-2 text-muted">{t('delete.keptList')}</p>
          </div>
          <div>
            <p className="t-title-s">{t('delete.riderTitle')}</p>
            <p className="t-body-s mt-2 text-muted">{t('delete.riderBody')}</p>
          </div>
          <LinkedText className="t-body-s" text={`[${t('legal.privacy')}]`} hrefs={['/legal/privacy']} />
        </aside>
      </div>
    </main>
  );
}
