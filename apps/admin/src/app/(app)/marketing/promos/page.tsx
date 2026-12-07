import { PromosWorkspace } from '@/components/marketing/promos';
import { serverApi } from '@/lib/server-api';

export const metadata = { title: 'Promo codes' };

export default async function PromosPage() {
  const [c, branding] = await Promise.all([
    serverApi<{ pricing_wholesale?: { currency?: string } }>('/config/public'),
    // The storefront address for shareable promo links; staff without settings access still get a relative link.
    serverApi<{ value?: { publicWebUrl?: string } }>('/admin/settings/branding').catch(() => null),
  ]);
  return <PromosWorkspace currency={c.pricing_wholesale?.currency ?? 'TZS'} webUrl={branding?.value?.publicWebUrl ?? ''} />;
}
