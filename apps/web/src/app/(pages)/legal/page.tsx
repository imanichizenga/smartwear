import type { Metadata } from 'next';
import type { LegalIndexItem } from '@/components/legal/legal-doc';
import { tServer } from '@/lib/i18n-server';
import { serverGet } from '@/lib/server';
import { LegalAppBar } from '@/components/legal/lang-switch';

type Props = { searchParams: Promise<{ lang?: string }> };
export const metadata: Metadata = { title: 'Legal', robots: { index: true, follow: true } };

export default async function Page({ searchParams }: Props) {
  const l = (await searchParams).lang === 'sw' ? 'sw' : 'en';
  const q = l === 'sw' ? '?lang=sw' : '';
  const idx = await serverGet<{ items: (LegalIndexItem & { updatedAt: string })[] }>(`/legal?locale=${l}`, 300);
  return (
    <main className="sw-container px-5 pb-16 md:pt-12">
      <div className="-mx-5 md:hidden">
        <LegalAppBar />
      </div>
      <div className="mx-auto max-w-[720px]">
        <h1 className="t-display-l">{tServer(l, 'legal.title')}</h1>
        <ul className="mt-8 divide-y divide-hairline border-y border-hairline">
          {[...(idx?.items ?? []), { slug: '', title: tServer(l, 'legal.deleteAccount'), updatedAt: '' }].map((d) => (
            <li key={d.slug || 'delete'}>
              <a href={d.slug ? `/legal/${d.slug}${q}` : `/account/delete${q}`} className="flex items-center justify-between gap-4 py-4 hover:text-accent">
                <span className="t-title-m">{d.title}</span>
                <span aria-hidden className="text-subtle">→</span>
              </a>
            </li>
          ))}
        </ul>
      </div>
    </main>
  );
}
