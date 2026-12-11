import type { Metadata } from 'next';
import { DeleteAccountScreen } from '@/screens/delete-account';

// Public and indexable: Google Play's "Data deletion" URL. Works without signing in.
export const metadata: Metadata = { title: 'Delete your account', robots: { index: true, follow: true }, alternates: { canonical: '/account/delete' } };

export default function Page() {
  return <DeleteAccountScreen />;
}
