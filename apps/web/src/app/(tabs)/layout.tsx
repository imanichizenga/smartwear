import { TabBar, TopBar } from '@/components/shell/app-shell';
import { TabFade } from '@/components/shell/tab-fade';

export default function TabsLayout({ children }: { children: React.ReactNode }) {
  return (
    <>
      <TopBar />
      <TabFade>{children}</TabFade>
      <TabBar />
    </>
  );
}
