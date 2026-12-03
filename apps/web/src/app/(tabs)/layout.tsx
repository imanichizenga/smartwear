import { ViewTransition } from 'react';
import { TabBar, TopBar } from '@/components/shell/app-shell';

export default function TabsLayout({ children }: { children: React.ReactNode }) {
  return (
    <>
      <TopBar />
      {/* Tab switches fade through (View Transitions; browsers without them just swap, as before). */}
      <ViewTransition>{children}</ViewTransition>
      <TabBar />
    </>
  );
}
