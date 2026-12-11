'use client';

import { Fragment, type ReactNode } from 'react';
import { NavLink } from '@/components/ui/nav-link';

/**
 * Renders a message whose [bracketed] parts are links, in order: "By continuing you agree to the [Terms of Service]
 * and [Privacy Policy]." with hrefs ['/legal/terms', '/legal/privacy']. Works in both languages.
 */
export function LinkedText({ text, hrefs, className, linkClassName = 'underline decoration-accent underline-offset-2' }: { text: string; hrefs: string[]; className?: string; linkClassName?: string }) {
  const parts: ReactNode[] = [];
  let i = 0;
  let n = 0;
  for (const m of text.matchAll(/\[([^\]]+)\]/g)) {
    parts.push(<Fragment key={`t${n}`}>{text.slice(i, m.index)}</Fragment>);
    const href = hrefs[n] ?? '/legal';
    parts.push(<NavLink key={`l${n}`} href={href} className={linkClassName}>{m[1]}</NavLink>);
    i = (m.index ?? 0) + m[0].length;
    n++;
  }
  parts.push(<Fragment key="end">{text.slice(i)}</Fragment>);
  return <p className={className}>{parts}</p>;
}
