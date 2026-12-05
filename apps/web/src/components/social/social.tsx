'use client';

import { useEffect, useId, useLayoutEffect, useRef, useState, type ReactNode } from 'react';
import { sourceGradients } from '@smartwear/design-tokens';
import type { Translate } from '@/lib/i18n';
import { str, strN, obj, type Json } from '@/lib/json';
import { cn } from '../ui/cn';

export type SocialSource = 'editorial' | 'instagram' | 'whatsapp' | 'facebook';

export const sourceOf = (j: Json | null | undefined): SocialSource => {
  const s = j ? strN(j, 'source') : null;
  return s === 'instagram' || s === 'whatsapp' || s === 'facebook' ? s : 'editorial';
};

/** Solid accent per source (progress underline). Source colours are only for rings, badges and that underline. */
export const sourceSolid = (s: SocialSource) => (s === 'editorial' ? 'var(--sw-accent)' : `var(--sw-${s}-ring)`);

/** The source's gradient as a CSS background (post frames, rings). */
export const sourceGradient = (s: Exclude<SocialSource, 'editorial'>, angle = 45) => `linear-gradient(${angle}deg, ${sourceGradients[`${s}Ring`].join(', ')})`;

/** "View on Instagram" / "View on Facebook" — WhatsApp statuses have no public page. */
export const viewOnKey = (s: SocialSource) => (s === 'facebook' ? 'social.viewOnFacebook' : 'social.viewOnInstagram');

/** Ring background: Instagram is a red-dominant sweep, WhatsApp green, Facebook blue, editorial the gold accent. */
export function ringBackground(s: SocialSource, seen: boolean) {
  if (seen) return 'var(--sw-hairline)';
  if (s === 'instagram') {
    const st = sourceGradients.instagramRing;
    return `conic-gradient(from var(--sw-ring-turn, 200deg), ${st.join(', ')}, ${st[0]})`;
  }
  if (s === 'whatsapp' || s === 'facebook') return sourceGradient(s);
  return 'var(--sw-accent)';
}

/** Bubble label: Instagram → @handle, Facebook → the Page name, WhatsApp → "WhatsApp", editorial → its title. */
export function storyLabel(t: Translate, st: Json) {
  const s = sourceOf(st);
  if (s === 'facebook') return strN(obj(st, 'account') ?? {}, 'name') ?? (str(st, 'title') || t('social.facebook'));
  if (s === 'instagram') {
    const h = strN(obj(st, 'account') ?? {}, 'handle');
    return h ? `@${h}` : str(st, 'title');
  }
  if (s === 'whatsapp') return t('social.whatsapp');
  return str(st, 'title');
}

/** "2h", "5m", "3d" — compact and localised. */
export function socialAgo(t: Translate, iso: string | null | undefined) {
  if (!iso) return '';
  const ms = Date.now() - new Date(iso).getTime();
  if (!Number.isFinite(ms)) return '';
  const m = Math.floor(ms / 60_000);
  if (m < 1) return t('social.ago.now');
  if (m < 60) return t('social.ago.m', { count: m });
  const h = Math.floor(m / 60);
  if (h < 24) return t('social.ago.h', { count: h });
  return t('social.ago.d', { count: Math.floor(h / 24) });
}

/** Tiny round source badge: gradient fill, canvas border, minimal white glyph (generic shapes, no logo files): Instagram
 * camera, WhatsApp bubble, Facebook a plain “f”. */
export function SourceBadge({ source, size = 16, border = true, className, label }: { source: SocialSource; size?: number; border?: boolean; className?: string; label?: string }) {
  const id = useId().replace(/:/g, '');
  if (source === 'editorial') return null;
  const ig = source === 'instagram';
  const stops = sourceGradients[`${source}Ring`];
  return (
    <svg width={size} height={size} viewBox="0 0 16 16" className={cn('shrink-0', className)} role="img" aria-label={label ?? { instagram: 'Instagram', whatsapp: 'WhatsApp', facebook: 'Facebook' }[source]}>
      <defs>
        <linearGradient id={`sb${id}`} x1="0" y1="1" x2="1" y2="0">
          {stops.map((c, i) => <stop key={i} offset={i / (stops.length - 1)} stopColor={c} />)}
        </linearGradient>
      </defs>
      {border && <circle cx="8" cy="8" r="8" fill="var(--sw-canvas)" />}
      <circle cx="8" cy="8" r={border ? 6.6 : 8} fill={`url(#sb${id})`} />
      {ig ? (
        <g fill="none" stroke="#fff" strokeWidth="1.1">
          <rect x="4.6" y="4.6" width="6.8" height="6.8" rx="2" />
          <circle cx="8" cy="8" r="1.6" />
          <circle cx="10.1" cy="5.9" r="0.45" fill="#fff" stroke="none" />
        </g>
      ) : source === 'facebook' ? (
        <path d="M9.9 4.5h-.8c-1.1 0-1.7.7-1.7 1.8v5.9M6.3 7.9h3.4" fill="none" stroke="#fff" strokeWidth="1.3" strokeLinecap="round" />
      ) : (
        <g fill="none" stroke="#fff" strokeWidth="1.05" strokeLinejoin="round" strokeLinecap="round">
          <path d="M5.3 10.3 4.4 11.8l1.8-.5A3.8 3.8 0 1 0 5.3 10.3Z" />
          <path d="M6.9 6.8 9.2 9.1" />
          <circle cx="6.9" cy="6.8" r=".55" fill="#fff" stroke="none" />
          <circle cx="9.2" cy="9.1" r=".55" fill="#fff" stroke="none" />
        </g>
      )}
    </svg>
  );
}

/** 2.5 px ring + 2.5 px canvas gap. Unseen social rings slowly rotate (CSS, off with prefers-reduced-motion). */
export function SourceRing({ source, seen, children, className, width = 2.5 }: { source: SocialSource; seen: boolean; children: ReactNode; className?: string; width?: number }) {
  const spin = !seen && source !== 'editorial';
  const ref = useRef<HTMLSpanElement>(null);
  const [onScreen, setOnScreen] = useState(true);
  // Paused while offscreen (the app's TickerMode does the same).
  useEffect(() => {
    const el = ref.current;
    if (!el || !spin) return;
    const io = new IntersectionObserver((e) => setOnScreen(e[0]?.isIntersecting ?? true));
    io.observe(el);
    return () => io.disconnect();
  }, [spin]);
  return (
    <span ref={ref} className={cn('block rounded-full', spin && 'sw-ring-spin', className)} style={{ padding: width, background: ringBackground(source, seen), animationPlayState: onScreen ? undefined : 'paused' }}>
      <span className="block h-full w-full rounded-full bg-canvas" style={{ padding: width }}>
        {children}
      </span>
    </span>
  );
}

/** Caption with hashtags/mentions dimmed, clamped to `lines` with a "more" toggle. */
export function SocialCaption({ text, lines = 3, className, t, expandable = true }: { text: string; lines?: number; className?: string; t: Translate; expandable?: boolean }) {
  const [open, setOpen] = useState(false);
  const [over, setOver] = useState(false);
  const ref = useRef<HTMLParagraphElement>(null);
  useLayoutEffect(() => {
    const el = ref.current;
    if (el && !open) setOver(el.scrollHeight > el.clientHeight + 1);
  }, [text, open]);
  const parts = text.split(/([#@][\wÀ-ɏ]+)/u);
  return (
    <div className={className}>
      <p ref={ref} className={cn('whitespace-pre-line', open && 'max-h-[45dvh] overflow-y-auto')} style={open ? undefined : { display: '-webkit-box', WebkitLineClamp: lines, WebkitBoxOrient: 'vertical', overflow: 'hidden' }}>
        {parts.map((p, i) => (i % 2 ? <span key={i} className="opacity-60">{p}</span> : p))}
      </p>
      {expandable && (over || open) && (
        <button type="button" onClick={(e) => { e.stopPropagation(); setOpen(!open); }} className="font-semibold opacity-60">
          {t(open ? 'social.less' : 'social.more')}
        </button>
      )}
    </div>
  );
}

/** Small frosted pill for dark media. */
export function FrostedPill({ children, className }: { children: ReactNode; className?: string }) {
  return (
    <span className={cn('t-label-s inline-flex items-center gap-1.5 rounded-full normal-case px-2 py-[3px] text-[#F5F2EC] backdrop-blur-md', className)} style={{ background: 'rgba(14,14,16,.38)' }}>
      {children}
    </span>
  );
}
