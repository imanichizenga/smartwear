import { Suspense } from 'react';
import type { Metadata } from 'next';
import { ProductListScreen } from '@/screens/product-list';
import { loadListing } from '@/lib/listing';
import { itemListLd, JsonLd } from '@/lib/seo';
import { getServerBrand } from '@/lib/brand-server';

type Props = { params: Promise<{ slug: string }>; searchParams: Promise<{ title?: string }> };

export async function generateMetadata({ params, searchParams }: Props): Promise<Metadata> {
  const { name } = await getServerBrand();
  const l = await loadListing('brand', decodeURIComponent((await params).slug), (await searchParams).title);
  const description = l.intro || `Shop ${l.title} at ${name}.`;
  return { title: l.title, description, alternates: { canonical: `/brand/${l.canonicalSlug}` }, openGraph: { title: `${l.title} · ${name}`, description } };
}

export default async function Page({ params, searchParams }: Props) {
  const slug = decodeURIComponent((await params).slug);
  const l = await loadListing('brand', slug, (await searchParams).title);
  return (
    <>
      <JsonLd data={itemListLd(l.title, l.first)} />
      <Suspense>
        <ProductListScreen brand={slug} title={l.title} intro={l.intro} initial={l.first} />
      </Suspense>
    </>
  );
}
