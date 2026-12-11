import { LiveOps } from '@/components/dispatch/live-ops';
import type { DispatchBoard } from '@/lib/ops';
import { serverApi } from '@/lib/server-api';
import { storeCurrency } from '@/lib/server-config';

export const metadata = { title: 'Live operations' };

export default async function DispatchPage() {
  const [board, currency] = await Promise.all([serverApi<DispatchBoard>('/admin/dispatch'), storeCurrency()]);
  return <LiveOps initial={board} currency={currency} />;
}
