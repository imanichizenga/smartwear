import { useId } from 'react';
import { cn } from '@/lib/cn';

export type SocialSource = 'instagram' | 'whatsapp' | 'facebook' | 'editorial';

/** Source colours — used only for rings, these badges and progress accents (never buttons or text). */
export const SOURCE_RING = {
  instagram: { stops: ['#FEDA75', '#FA7E1E', '#D62976', '#D62976', '#962FBF'], solid: '#E1306C' },
  whatsapp: { stops: ['#25D366', '#128C7E'], solid: '#25D366' },
  facebook: { stops: ['#18ACFE', '#0866FF', '#0163E0'], solid: '#0866FF' },
} as const;

/**
 * Tiny round source badge: the source gradient as fill, a minimal white glyph inside (generic shapes — no official
 * logo files). Instagram = rounded square + circle + dot; WhatsApp = speech bubble + handset; Facebook = a plain “f”.
 */
export function SourceBadge({ source, size = 16, ring = true, className, title }: { source: 'instagram' | 'whatsapp' | 'facebook'; size?: number; ring?: boolean; className?: string; title?: string }) {
  const id = useId().replace(/:/g, '');
  const ig = source === 'instagram';
  const stops = SOURCE_RING[source].stops;
  return (
    <svg width={size} height={size} viewBox="0 0 16 16" className={cn('shrink-0', className)} role="img" aria-label={title ?? (ig ? 'Instagram' : source === 'facebook' ? 'Facebook' : 'WhatsApp')}>
      <defs>
        <linearGradient id={`g${id}`} x1="0" y1="1" x2="1" y2="0">
          {stops.map((c, i) => <stop key={i} offset={i / (stops.length - 1)} stopColor={c} />)}
        </linearGradient>
      </defs>
      {ring && <circle cx="8" cy="8" r="8" fill="var(--sw-canvas, #fff)" />}
      <circle cx="8" cy="8" r={ring ? 6.6 : 8} fill={`url(#g${id})`} />
      {ig ? (
        <g fill="none" stroke="#fff" strokeWidth="1.1">
          <rect x="4.6" y="4.6" width="6.8" height="6.8" rx="2" />
          <circle cx="8" cy="8" r="1.6" />
          <circle cx="10.1" cy="5.9" r="0.35" fill="#fff" stroke="none" />
        </g>
      ) : source === 'facebook' ? (
        <path d="M9.9 4.5h-.8c-1.1 0-1.7.7-1.7 1.8v5.9M6.3 7.9h3.4" fill="none" stroke="#fff" strokeWidth="1.3" strokeLinecap="round" />
      ) : (
        <g fill="none" stroke="#fff" strokeWidth="1.05" strokeLinejoin="round">
          <path d="M8 4.2a3.8 3.8 0 0 1 3.3 5.7l.5 1.9-1.9-.5A3.8 3.8 0 1 1 8 4.2Z" />
          <path d="M6.7 6.6c.1.9.9 2 2 2.4l.5-.5.8.4-.2.7c-1.6-.1-3.2-1.6-3.4-3.3l.7-.2.4.8Z" fill="#fff" stroke="none" />
        </g>
      )}
    </svg>
  );
}

/** Story-style ring around an avatar/thumbnail in the source colour (editorial = gold accent). */
export function SourceRing({ source, seen, children, className }: { source: SocialSource; seen?: boolean; children: React.ReactNode; className?: string }) {
  const bg = seen
    ? 'var(--sw-hairline)'
    : source === 'instagram'
      ? `conic-gradient(from 200deg, ${SOURCE_RING.instagram.stops.join(', ')}, ${SOURCE_RING.instagram.stops[0]})`
      : source === 'whatsapp' || source === 'facebook'
        ? `linear-gradient(45deg, ${SOURCE_RING[source].stops.join(', ')})`
        : 'var(--sw-accent)';
  return (
    <div className={cn('rounded-full p-[2.5px]', className)} style={{ background: bg }}>
      <div className="rounded-full bg-canvas p-[2.5px]">{children}</div>
    </div>
  );
}
