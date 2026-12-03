'use client';

import { useEffect, useState } from 'react';
import { RotateCcw, Upload } from 'lucide-react';
import { BRAND_NAMES, rojWeb, type BrandVersion } from '@smartwear/brand';
import { BrandMark, Wordmark } from '@/components/brand/BrandMark';
import { LoaderA } from '@/components/brand/LoaderA';
import { Button } from '@/components/ui/button';
import { MediaPicker } from '@/components/ui/pickers';
import { Card, CardHeader, Chip } from '@/components/ui/primitives';
import { BrandProvider, useBrand } from '@/lib/brand';
import { cn } from '@/lib/cn';
import type { MediaOut } from '@/lib/types';

type Value = Record<string, unknown>;

const OPTIONS: { v: BrandVersion; title: string; body: string }[] = [
  { v: 'roomofjeans', title: 'Room Of Jeans (default)', body: 'Animated gold intro, gold loader and the moving-gold wordmark.' },
  { v: 'atelier', title: 'SmartWear Atelier (classic)', body: 'The original Atelier A loader and SMARTWEAR wordmark, exactly as before.' },
];

const OVERRIDES: { key: 'brandIntroMediaId' | 'brandLoaderMediaId' | 'brandLogoMediaId'; media: 'intro' | 'loader' | 'logo'; label: string; help: string; bundled: string }[] = [
  { key: 'brandIntroMediaId', media: 'intro', label: 'Intro animation', help: 'Animated WebP, square, plays once when the app or website opens.', bundled: rojWeb.intro(256) },
  { key: 'brandLoaderMediaId', media: 'loader', label: 'Loader', help: 'Animated WebP, square, transparent, loops. Keep it under 140 KB.', bundled: rojWeb.loader(96) },
  { key: 'brandLogoMediaId', media: 'logo', label: 'Logo', help: 'Square PNG/WebP. Shown where the logo appears in the apps.', bundled: rojWeb.logo(128) },
];

/**
 * Settings → Business & branding → Brand version: two large cards with live previews of each version's intro,
 * loader and wordmark, plus optional uploads that replace the bundled Room Of Jeans media. Saving goes through the
 * page's normal Save bar (settings cache invalidation makes it live everywhere).
 */
export function BrandVersionPanel({ value, onChange }: { value: Value; onChange: (v: Value) => void }) {
  const current: BrandVersion = value.brandVersion === 'atelier' ? 'atelier' : 'roomofjeans';
  return (
    <Card className="mb-4">
      <CardHeader
        title="Brand version"
        description="Which brand the customer app, the website and this admin show. App icons, the app name and the phone's launch screen are built into the app and stay Room Of Jeans."
      />
      <div role="radiogroup" aria-label="Brand version" className="grid gap-4 p-5 md:grid-cols-2">
        {OPTIONS.map((o) => {
          const on = current === o.v;
          return (
            <button
              key={o.v}
              type="button"
              role="radio"
              aria-checked={on}
              onClick={() => onChange({ ...value, brandVersion: o.v })}
              className={cn('flex flex-col overflow-hidden rounded-md border text-left transition-[border-color,box-shadow] duration-150 disabled:cursor-not-allowed', on ? 'border-ink shadow-[0_0_0_1px_var(--sw-ink)]' : 'border-hairline hover:border-ink/40')}
            >
              <BrandProvider seed={{ version: o.v, name: BRAND_NAMES[o.v], media: { intro: null, loader: null, logo: null } }}>
                <Preview active={on} />
              </BrandProvider>
              <span className="flex items-start gap-3 p-4">
                <span className={cn('mt-0.5 flex size-4 shrink-0 items-center justify-center rounded-full border', on ? 'border-ink' : 'border-ink/30')} aria-hidden>
                  {on && <span className="size-2 rounded-full bg-ink" />}
                </span>
                <span className="min-w-0">
                  <span className="block text-sm font-semibold">{o.title}</span>
                  <span className="mt-0.5 block text-[13px] text-muted">{o.body}</span>
                </span>
              </span>
            </button>
          );
        })}
      </div>
      {current === 'roomofjeans' && (
        <div className="border-t border-hairline">
          <div className="px-5 pt-4">
            <h4 className="text-[13px] font-semibold">Replace the bundled media (optional)</h4>
            <p className="mt-0.5 text-[13px] text-muted">Uploads are served from your storage/CDN. The files that ship with the apps are always the fallback.</p>
          </div>
          <ul className="divide-y divide-hairline">
            {OVERRIDES.map((o) => (
              <OverrideRow key={o.key} spec={o} id={(value[o.key] as string | null) ?? null} onChange={(id) => onChange({ ...value, [o.key]: id })} />
            ))}
          </ul>
        </div>
      )}
    </Card>
  );
}

/** Intro (replayable), loader and wordmark of the version in the surrounding BrandProvider. */
function Preview({ active }: { active: boolean }) {
  const b = useBrand();
  const [run, setRun] = useState(0);
  return (
    <span className="relative flex h-[188px] items-center justify-center gap-6 bg-canvas text-ink" data-theme="dark" onMouseEnter={() => setRun((n) => n + 1)}>
      {b.isRoj ? (
        // eslint-disable-next-line @next/next/no-img-element -- the intro is an animated WebP (plays once; hover replays)
        <img key={run} src={`${b.introSrc}${run ? `#r${run}` : ''}`} alt="" width={120} height={120} className="size-[120px]" draggable={false} />
      ) : (
        <BrandMark size={72} />
      )}
      <span className="flex flex-col items-center gap-3">
        <LoaderA size="lg" />
        <Wordmark />
      </span>
      {active && (
        <Chip tone="success" className="absolute right-3 top-3">
          Live
        </Chip>
      )}
    </span>
  );
}

function OverrideRow({ spec, id, onChange }: { spec: (typeof OVERRIDES)[number]; id: string | null; onChange: (id: string | null) => void }) {
  const [open, setOpen] = useState(false);
  const [picked, setPicked] = useState<MediaOut | null>(null);
  const saved = useSavedOverrideUrl(spec.media, id);
  // A freshly picked file: the original isn't public until saved, so show the pipeline's still as a preview.
  const src = picked && picked.id === id ? picked.url : id ? saved : spec.bundled;
  return (
    <li className="flex items-center gap-4 px-5 py-4">
      <span data-theme="dark" className="flex size-14 shrink-0 items-center justify-center overflow-hidden rounded-sm bg-canvas">
        {/* eslint-disable-next-line @next/next/no-img-element -- preview of a static brand file */}
        {src ? <img src={src} alt="" className="size-full object-contain" /> : <LoaderA size="sm" />}
      </span>
      <span className="min-w-0 flex-1">
        <span className="flex items-center gap-2 text-sm font-semibold">
          {spec.label}
          <Chip tone={id ? 'info' : 'neutral'}>{id ? 'Uploaded' : 'Bundled'}</Chip>
        </span>
        <span className="mt-0.5 block text-[13px] text-muted">{spec.help}</span>
      </span>
      <span className="flex shrink-0 gap-2">
        <Button size="sm" variant="secondary" icon={<Upload strokeWidth={1.5} />} onClick={() => setOpen(true)}>
          {id ? 'Replace' : 'Upload'}
        </Button>
        {id && (
          <Button size="sm" variant="ghost" icon={<RotateCcw strokeWidth={1.5} />} onClick={() => onChange(null)}>
            Use bundled default
          </Button>
        )}
      </span>
      <MediaPicker
        open={open}
        onOpenChange={setOpen}
        purpose="branding"
        title={`Choose the ${spec.label.toLowerCase()}`}
        onPick={(m) => {
          if (!m[0]) return;
          setPicked(m[0]);
          onChange(m[0].id);
        }}
      />
    </li>
  );
}

/** URL of a saved override, from the public config the apps read (null until it loads). */
function useSavedOverrideUrl(kind: 'intro' | 'loader' | 'logo', id: string | null) {
  const [url, setUrl] = useState<string | null>(null);
  useEffect(() => {
    if (!id) return;
    let live = true;
    fetch('/api/v1/config/public', { credentials: 'same-origin' })
      .then((r) => (r.ok ? r.json() : null))
      .then((c: { branding?: { brandMedia?: Record<string, string | null> } } | null) => live && setUrl(c?.branding?.brandMedia?.[kind] ?? null))
      .catch(() => undefined);
    return () => {
      live = false;
    };
  }, [kind, id]);
  return url;
}
