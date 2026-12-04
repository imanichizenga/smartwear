import type { Metadata } from 'next';
import { PostsScreen } from '@/components/social/posts';

export const metadata: Metadata = { title: 'From our Instagram', alternates: { canonical: '/posts' } };

export default function Page() {
  return <PostsScreen />;
}
