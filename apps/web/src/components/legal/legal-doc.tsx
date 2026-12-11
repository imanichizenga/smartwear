import { Suspense } from 'react';
import { TriangleAlert } from 'lucide-react';
import { tServer } from '@/lib/i18n-server';
import { LegalAppBar, LegalLangSwitch, PrintButton } from './lang-switch';

export type LegalDoc = { key: string; slug: string; title: string; locale: 'en' | 'sw'; version: number; updatedAt: string; draft: boolean; draftNotice: string | null; html: string };
export type LegalIndexItem = { slug: string; title: string };

const fmtDate = (d: string, locale: 'en' | 'sw') => new Date(`${d}T12:00:00Z`).toLocaleDateString(locale === 'sw' ? 'sw-TZ' : 'en-GB', { day: 'numeric', month: 'long', year: 'numeric' });

/** A public legal document: editorial title, version line, draft notice, the sanitised body, and the other documents. */
export function LegalDocView({ doc, others }: { doc: LegalDoc; others: LegalIndexItem[] }) {
  const l = doc.locale;
  const q = l === 'sw' ? '?lang=sw' : '';
  return (
    <main className="sw-container px-5 pb-16 md:pt-12">
      <div className="-mx-5 md:hidden">
        <LegalAppBar />
      </div>
      <article className="mx-auto max-w-[720px]">
        <div className="flex flex-wrap items-center justify-between gap-3">
          <p className="t-label-s uppercase tracking-[0.14em] text-subtle">{tServer(l, 'legal.title')}</p>
          <div className="flex items-center gap-1">
            <Suspense>
              <LegalLangSwitch locale={l} />
            </Suspense>
            <PrintButton label={tServer(l, 'legal.print')} />
          </div>
        </div>
        <h1 className="t-display-l mt-3">{doc.title}</h1>
        <p className="t-body-s mt-2 text-muted">{tServer(l, 'legal.version', { version: doc.version, date: fmtDate(doc.updatedAt, l) })}</p>
        {doc.draftNotice && (
          <div role="note" className="legal-draft mt-6 flex items-start gap-3 rounded-md border border-warning/40 bg-warning-soft px-4 py-3">
            <TriangleAlert className="mt-0.5 size-4 shrink-0 text-warning" strokeWidth={1.75} aria-hidden />
            <p className="t-body-s font-semibold">{doc.draftNotice}</p>
          </div>
        )}
        {/* The API renders the Markdown and sanitises it (allow-listed tags, safe links only). */}
        <div className="legal-prose mt-8" dangerouslySetInnerHTML={{ __html: doc.html }} />
        <nav className="no-print mt-14 border-t border-hairline pt-6" aria-label={tServer(l, 'legal.more')}>
          <p className="t-title-s">{tServer(l, 'legal.more')}</p>
          <ul className="mt-3 flex flex-wrap gap-x-6 gap-y-2">
            {others.filter((o) => o.slug !== doc.slug).map((o) => (
              <li key={o.slug}>
                <a href={`/legal/${o.slug}${q}`} className="t-body-m underline decoration-hairline underline-offset-4 hover:decoration-accent">{o.title}</a>
              </li>
            ))}
            <li>
              <a href={`/account/delete${q}`} className="t-body-m underline decoration-hairline underline-offset-4 hover:decoration-accent">{tServer(l, 'legal.deleteAccount')}</a>
            </li>
          </ul>
        </nav>
      </article>
    </main>
  );
}
