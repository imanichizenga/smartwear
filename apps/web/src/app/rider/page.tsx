import type { Metadata } from 'next';
import { GetRiderAppScreen } from '@/screens/get-rider-app';

export const metadata: Metadata = { title: 'Get the Rider app', robots: { index: false, follow: false } };
export default function Page() {
  return <GetRiderAppScreen />;
}
