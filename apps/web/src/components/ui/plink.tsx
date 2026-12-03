'use client';

import Link, { useLinkStatus } from 'next/link';
import { useState, type CSSProperties, type MouseEvent, type ReactNode } from 'react';
import { useMinimumPending } from '@/lib/use-pending';
import { ALoader } from './aloader';
import { cn } from './cn';
import { useReportPending } from './nav-progress';

/**
 * The app's PressableLink for the web: a real <a href> (open in new tab, crawlable) whose tap scales gently and,
 * while it navigates — `onNavigate` running (prefetch → route), or Next's own navigation still loading
 * (useLinkStatus) — shows a frosted brand loader over the card.
 */
export function PLink({
  href,
  onNavigate,
  children,
  className,
  style,
  overlay = true,
  scale = true,
  label,
  replace,
}: {
  href: string;
  onNavigate?: () => unknown;
  children: ReactNode;
  className?: string;
  style?: CSSProperties;
  overlay?: boolean;
  scale?: boolean;
  label?: string;
  replace?: boolean;
}) {
  const [pending, setPending] = useState(false);
  const onClick = async (e: MouseEvent<HTMLAnchorElement>) => {
    if (!onNavigate || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey || e.button !== 0) return;
    e.preventDefault();
    if (pending) return;
    setPending(true);
    const t0 = Date.now();
    try {
      await onNavigate();
    } finally {
      const left = 300 - (Date.now() - t0);
      setTimeout(() => setPending(false), Math.max(0, left) + 400);
    }
  };
  return (
    <Link href={href} replace={replace} onClick={onClick} aria-label={label} aria-busy={pending || undefined} className={cn('relative block', scale && 'press', className)} style={style}>
      {children}
      <CardPending own={pending} overlay={overlay} />
    </Link>
  );
}

/** Lives inside the Link so useLinkStatus sees this link's navigation. */
function CardPending({ own, overlay }: { own: boolean; overlay: boolean }) {
  const { pending } = useLinkStatus();
  const shown = useMinimumPending(pending);
  useReportPending(pending || own);
  if (!(own || shown) || !overlay) return null;
  return (
    <span className="absolute inset-0 z-10 flex items-center justify-center">
      <ALoader size="md" backdrop />
    </span>
  );
}
