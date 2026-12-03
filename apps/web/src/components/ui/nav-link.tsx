'use client';

import Link, { useLinkStatus, type LinkProps } from 'next/link';
import type { AnchorHTMLAttributes, ReactNode } from 'react';
import type { LoaderSize } from '@smartwear/brand';
import { useMinimumPending } from '@/lib/use-pending';
import { ALoader } from './aloader';
import { useReportPending } from './nav-progress';

type AnchorProps = Omit<AnchorHTMLAttributes<HTMLAnchorElement>, keyof LinkProps | 'children'>;

/**
 * Swaps `icon` for the brand loader in place (same box, 150 ms cross-fade, ≥ 300 ms) while the enclosing Link's
 * navigation is pending, then the icon returns. Must render inside a next/link (NavLink does that for you).
 */
export function LinkPendingIcon({ icon, size = 'sm' }: { icon: ReactNode; size?: LoaderSize }) {
  const { pending } = useLinkStatus();
  const shown = useMinimumPending(pending);
  useReportPending(pending);
  return (
    <span className="sw-swap" data-pending={shown}>
      <span className="sw-swap-content flex">{icon}</span>
      <span className="sw-swap-loader flex" aria-hidden>
        {shown && <ALoader size={size} />}
      </span>
    </span>
  );
}

export interface NavLinkProps extends LinkProps, AnchorProps {
  /** Icon to swap for the loader while the route loads. Without one, only the top bar shows progress. */
  icon?: ReactNode;
  loaderSize?: LoaderSize;
  children?: ReactNode;
}

function Progress() {
  useReportPending(useLinkStatus().pending);
  return null;
}

/**
 * The web's AppLink: every navigation link goes through it (eslint `no-restricted-imports` on next/link). Links that
 * lay out their own icon slot (tab bar, header) render `<LinkPendingIcon>` where the icon goes, inside `children`.
 */
export function NavLink({ icon, loaderSize = 'sm', children, ...props }: NavLinkProps) {
  return (
    <Link {...props}>
      {icon ? <LinkPendingIcon icon={icon} size={loaderSize} /> : <Progress />}
      {children}
    </Link>
  );
}
