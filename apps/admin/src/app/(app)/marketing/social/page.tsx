import { Suspense } from 'react';
import { SocialWorkspace } from '@/components/marketing/social';

export const metadata = { title: 'Social' };

export default function SocialPage() {
  return (
    <Suspense>
      <SocialWorkspace />
    </Suspense>
  );
}
