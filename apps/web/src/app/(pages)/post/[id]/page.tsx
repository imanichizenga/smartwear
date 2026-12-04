import type { Metadata } from 'next';
import { PostScreen } from '@/components/social/posts';
import { getServerBrand } from '@/lib/brand-server';
import type { Json } from '@/lib/json';
import { serverGet, slim } from '@/lib/server';

type Props = { params: Promise<{ id: string }> };

/** OG image = the post's first slide (largest JPEG rendition). */
function ogImage(p: Json | null): string | undefined {
  const m = ((p?.slides as Json[] | undefined) ?? [])[0];
  if (!m) return undefined;
  const jpeg = [...((m.sources as Record<string, { width: number; url: string }[]> | undefined)?.jpeg ?? [])].sort((a, b) => b.width - a.width);
  return jpeg[0]?.url ?? (m.url as string | undefined);
}

export async function generateMetadata({ params }: Props): Promise<Metadata> {
  const { id } = await params;
  const [p, brand] = await Promise.all([serverGet<Json>(`/social/posts/${encodeURIComponent(id)}`), getServerBrand()]);
  if (!p) return { title: brand.name, robots: { index: false } };
  const handle = (p.account as Json | undefined)?.handle as string | undefined;
  const title = handle ? `@${handle} on Instagram — ${brand.name}` : brand.name;
  const description = String(p.caption ?? '').slice(0, 150);
  const image = ogImage(p);
  return {
    title,
    description,
    alternates: { canonical: `/post/${id}` },
    openGraph: { type: 'article', title, description, images: image ? [{ url: image, alt: description || title }] : undefined },
    twitter: { card: 'summary_large_image', title, description, images: image ? [image] : undefined },
  };
}

export default async function Page({ params }: Props) {
  const { id } = await params;
  const p = await serverGet<Json>(`/social/posts/${encodeURIComponent(id)}`);
  return <PostScreen id={id} initial={p ? slim(p) : null} />;
}
