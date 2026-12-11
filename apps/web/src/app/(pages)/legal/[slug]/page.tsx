import type { Metadata } from 'next';
import { notFound } from 'next/navigation';
import { LegalDocView, type LegalDoc, type LegalIndexItem } from '@/components/legal/legal-doc';
import { getServerBrand } from '@/lib/brand-server';
import { serverGet } from '@/lib/server';

type Props = { params: Promise<{ slug: string }>; searchParams: Promise<{ lang?: string }> };
const SLUGS = ['privacy', 'terms', 'rider-terms', 'delivery-returns', 'cookies'];

async function load(slug: string, lang?: string) {
  if (!SLUGS.includes(slug)) return null;
  const locale = lang === 'sw' ? 'sw' : 'en';
  const [doc, idx] = await Promise.all([serverGet<LegalDoc>(`/legal/${slug}?locale=${locale}`, 300), serverGet<{ items: LegalIndexItem[] }>(`/legal?locale=${locale}`, 300)]);
  return doc ? { doc, others: idx?.items ?? [] } : null;
}

export async function generateMetadata({ params, searchParams }: Props): Promise<Metadata> {
  const { slug } = await params;
  const { lang } = await searchParams;
  const [d, brand] = await Promise.all([load(slug, lang), getServerBrand()]);
  if (!d) return { title: 'Legal' };
  return {
    title: d.doc.title,
    description: `${d.doc.title} · ${brand.name}`,
    // Public and indexable: the stores and the PDPA require these to be reachable without signing in.
    robots: { index: true, follow: true },
    alternates: { canonical: `/legal/${slug}`, languages: { en: `/legal/${slug}`, sw: `/legal/${slug}?lang=sw` } },
  };
}

export default async function Page({ params, searchParams }: Props) {
  const { slug } = await params;
  const d = await load(slug, (await searchParams).lang);
  if (!d) notFound();
  return <LegalDocView doc={d.doc} others={d.others} />;
}
