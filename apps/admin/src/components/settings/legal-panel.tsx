'use client';

import { useEffect, useRef, useState } from 'react';
import { useQuery } from '@tanstack/react-query';
import { Bold, ExternalLink, Heading2, Heading3, Italic, Link2, List, ListOrdered, Sparkles, TriangleAlert } from 'lucide-react';
import { Button } from '@/components/ui/button';
import { Field, Input } from '@/components/ui/field';
import { Tabs } from '@/components/ui/kit';
import { Card, CardHeader, Chip, Switch } from '@/components/ui/primitives';
import { api } from '@/lib/api';
import { cn } from '@/lib/cn';

type Doc = { version: number; updatedAt: string; draft: boolean; en: string; sw: string };
type Value = Record<string, unknown>;

const DOCS = [
  { key: 'privacyPolicy', slug: 'privacy', label: 'Privacy Policy', accept: true },
  { key: 'termsOfService', slug: 'terms', label: 'Terms of Service', accept: true },
  { key: 'riderTerms', slug: 'rider-terms', label: 'Rider terms', accept: true },
  { key: 'deliveryAndReturnsPolicy', slug: 'delivery-returns', label: 'Delivery & returns', accept: false },
  { key: 'cookieNotice', slug: 'cookies', label: 'Cookie notice', accept: false },
] as const;
type DocKey = (typeof DOCS)[number]['key'];

const today = () => new Date().toISOString().slice(0, 10);

/**
 * Settings → Legal (M10 §2): company details, then each public document in English and Swahili Markdown with a
 * formatting toolbar and a live preview rendered by the API (placeholders filled, sanitised: exactly the public
 * page). "Publish new version" bumps the version and date; for the Terms, Privacy Policy and Rider terms that asks
 * everyone to accept again on their next open. The page's Save button stores it all.
 */
export function LegalPanel({ value, onChange }: { value: Value; onChange: (v: Value) => void }) {
  const branding = useQuery({ queryKey: ['settings', 'branding'], queryFn: () => api<{ value: { publicWebUrl?: string; supportEmail?: string; supportPhone?: string } }>('/admin/settings/branding') });
  const noEmail = branding.data && !String(value.privacyEmail ?? '').trim() && !branding.data.value.supportEmail;
  const noPhone = branding.data && !branding.data.value.supportPhone;
  const publicWebUrl = branding.data?.value.publicWebUrl;
  const [key, setKey] = useState<DocKey>('privacyPolicy');
  const [lang, setLang] = useState<'en' | 'sw'>('en');
  const meta = DOCS.find((d) => d.key === key)!;
  const doc = (value[key] ?? { version: 1, updatedAt: today(), draft: true, en: '', sw: '' }) as Doc;
  const setDoc = (patch: Partial<Doc>) => onChange({ ...value, [key]: { ...doc, ...patch } });
  const set = (k: string, v: string) => onChange({ ...value, [k]: v });
  const text = doc[lang] ?? '';
  const web = (publicWebUrl ?? '').replace(/\/$/, '');

  return (
    <div className="grid gap-4">
      <Card>
        <CardHeader title="Company" description="Filled into the documents wherever they say {{company}}, {{address}} and {{email}}." />
        {(noEmail || noPhone) && (
          <p className="mx-5 mt-4 flex items-center gap-2 rounded-sm bg-warning-soft px-3 py-2 text-[13px]" data-testid="legal-contact-missing">
            <TriangleAlert className="size-4 shrink-0 text-warning" strokeWidth={1.75} />
            The documents show “—” for {noEmail && noPhone ? 'the email and phone' : noEmail ? 'the email' : 'the phone'}. Add {noEmail ? 'a privacy email here or a support email' : 'a support phone'}{noEmail && noPhone ? ' and phone' : ''} in Settings → Business & branding.
          </p>
        )}
        <div className="grid gap-4 p-5 md:grid-cols-3">
          <Field label="Registered company name" help="Empty: the store name.">
            {(id) => <Input id={id} value={String(value.companyName ?? '')} placeholder="Room Of Jeans Company Limited" onChange={(e) => set('companyName', e.target.value)} />}
          </Field>
          <Field label="Address">{(id) => <Input id={id} value={String(value.address ?? '')} placeholder="Plot 12, Mikocheni, Dar es Salaam" onChange={(e) => set('address', e.target.value)} />}</Field>
          <Field label="Privacy email" help="Empty: the support email.">
            {(id) => <Input id={id} type="email" value={String(value.privacyEmail ?? '')} placeholder="privacy@roomofjeans.co.tz" onChange={(e) => set('privacyEmail', e.target.value)} />}
          </Field>
        </div>
      </Card>

      <Card>
        <div className="border-b border-hairline px-5 pt-3">
          <Tabs id="legal-doc" tabs={DOCS.map((d) => ({ key: d.key, label: d.label }))} value={key} onChange={setKey} />
        </div>
        <div className="flex flex-wrap items-center justify-between gap-3 px-5 py-4">
          <div className="flex flex-wrap items-center gap-2 text-[13px] text-muted">
            <span className="font-semibold text-ink">Version {doc.version}</span>
            <span>· last updated {doc.updatedAt}</span>
            {doc.draft ? <Chip tone="warning" dot>Draft</Chip> : <Chip tone="success" dot>Published</Chip>}
          </div>
          <div className="flex flex-wrap items-center gap-2">
            {web && (
              <a href={`${web}/legal/${meta.slug}`} target="_blank" rel="noreferrer" className="inline-flex h-9 items-center gap-1.5 rounded-sm px-3 text-[13px] font-semibold text-muted hover:bg-ink/5 hover:text-ink">
                View page <ExternalLink className="size-3.5" strokeWidth={1.5} />
              </a>
            )}
            <Button size="sm" variant="secondary" icon={<Sparkles strokeWidth={1.5} />} onClick={() => setDoc({ version: doc.version + 1, updatedAt: today() })} data-testid="legal-publish">
              Publish new version
            </Button>
          </div>
        </div>
        <div className="mx-5 mb-4 flex items-start gap-3 rounded-sm bg-warning-soft px-4 py-3 text-[13px]">
          <TriangleAlert className="mt-0.5 size-4 shrink-0 text-warning" strokeWidth={1.75} />
          <div className="flex-1">
            <p className="font-semibold">Have this reviewed by a lawyer in Tanzania before launch.</p>
            <p className="mt-0.5 text-muted">While “Draft” is on, the public page says so at the top. Turn it off once the text is approved.</p>
          </div>
          <Switch checked={doc.draft} onCheckedChange={(v) => setDoc({ draft: v })} label="Draft" />
        </div>
        <p className="mx-5 mb-4 text-xs text-muted">
          {meta.accept
            ? 'Fix a typo: edit and Save. Change what it says: Publish new version, then Save. Everyone is asked to accept again on their next open.'
            : 'Edit and Save. Publish new version to show a new date.'}
        </p>
        <div className="flex items-center gap-2 px-5">
          <Tabs id="legal-lang" tabs={[{ key: 'en', label: 'English' }, { key: 'sw', label: 'Kiswahili' }]} value={lang} onChange={setLang} />
          {lang === 'sw' && !doc.sw.trim() && <span className="text-xs text-muted">Empty: Swahili readers see the English text.</span>}
        </div>
        <Editor key={`${key}-${lang}`} value={text} onChange={(v) => setDoc({ [lang]: v } as Partial<Doc>)} />
      </Card>
    </div>
  );
}

function Editor({ value, onChange }: { value: string; onChange: (v: string) => void }) {
  const ref = useRef<HTMLTextAreaElement>(null);
  const [preview, setPreview] = useState<{ html: string; unknown: string[] } | null>(null);
  // Live preview from the API (debounced): placeholders filled and sanitised exactly as on the public page.
  useEffect(() => {
    let live = true;
    const t = setTimeout(() => {
      void api<{ html: string; unknownPlaceholders: string[] }>('/admin/legal/preview', { body: { markdown: value } })
        .then((r) => live && setPreview({ html: r.html, unknown: r.unknownPlaceholders }))
        .catch(() => {});
    }, 350);
    return () => {
      live = false;
      clearTimeout(t);
    };
  }, [value]);

  /** Wrap the selection (or insert at the start of each selected line) and keep the cursor sensible. */
  const apply = (kind: 'bold' | 'italic' | 'h2' | 'h3' | 'ul' | 'ol' | 'link') => {
    const el = ref.current;
    if (!el) return;
    const { selectionStart: a, selectionEnd: b } = el;
    const sel = value.slice(a, b);
    let next = value;
    let caret = b;
    if (kind === 'bold' || kind === 'italic') {
      const m = kind === 'bold' ? '**' : '*';
      next = value.slice(0, a) + m + (sel || 'text') + m + value.slice(b);
      caret = a + m.length + (sel || 'text').length + m.length;
    } else if (kind === 'link') {
      const t = sel || 'link text';
      next = `${value.slice(0, a)}[${t}](https://)${value.slice(b)}`;
      caret = a + t.length + 3;
    } else {
      const start = value.lastIndexOf('\n', a - 1) + 1;
      const prefix = kind === 'h2' ? '## ' : kind === 'h3' ? '### ' : kind === 'ul' ? '- ' : '1. ';
      const block = value.slice(start, b).split('\n').map((l) => prefix + l.replace(/^(#{1,6} |- |\d+\. )/, '')).join('\n');
      next = value.slice(0, start) + block + value.slice(b);
      caret = start + block.length;
    }
    onChange(next);
    requestAnimationFrame(() => {
      el.focus();
      el.setSelectionRange(caret, caret);
    });
  };
  const btn = (kind: Parameters<typeof apply>[0], icon: React.ReactNode, label: string) => (
    <button type="button" onMouseDown={(e) => { e.preventDefault(); apply(kind); }} aria-label={label} title={label} className="flex size-8 items-center justify-center rounded-xs text-muted hover:bg-ink/5 hover:text-ink [&>svg]:size-4">
      {icon}
    </button>
  );

  return (
    <div className="grid gap-4 p-5 lg:grid-cols-2">
      <div className="rounded-sm border border-hairline bg-surface focus-within:border-ink">
        <div className="flex flex-wrap gap-0.5 border-b border-hairline p-1">
          {btn('h2', <Heading2 strokeWidth={1.75} />, 'Heading')}
          {btn('h3', <Heading3 strokeWidth={1.75} />, 'Subheading')}
          {btn('bold', <Bold strokeWidth={1.75} />, 'Bold')}
          {btn('italic', <Italic strokeWidth={1.75} />, 'Italic')}
          {btn('ul', <List strokeWidth={1.75} />, 'Bulleted list')}
          {btn('ol', <ListOrdered strokeWidth={1.75} />, 'Numbered list')}
          {btn('link', <Link2 strokeWidth={1.75} />, 'Link')}
        </div>
        <textarea
          ref={ref}
          value={value}
          onChange={(e) => onChange(e.target.value)}
          aria-label="Document text (Markdown)"
          spellCheck
          className="block h-[560px] w-full resize-y bg-transparent px-3 py-2.5 font-mono text-[12.5px] leading-6 outline-none"
          data-testid="legal-editor"
        />
        <p className="border-t border-hairline px-3 py-2 text-[11.5px] text-subtle">
          Placeholders: {'{{brand}} {{company}} {{address}} {{email}} {{phone}} {{deleteUrl}} {{pingDays}} {{chatHours}}'}
        </p>
      </div>
      <div className="min-w-0">
        <p className="mb-2 text-[11px] font-semibold uppercase tracking-[0.14em] text-subtle">Preview</p>
        {preview?.unknown.length ? (
          <p className="mb-2 text-xs text-danger">Unknown placeholder{preview.unknown.length > 1 ? 's' : ''}: {preview.unknown.map((p) => `{{${p}}}`).join(', ')}</p>
        ) : null}
        <article
          className={cn('legal-prose h-[600px] overflow-y-auto rounded-sm border border-hairline bg-canvas px-6 py-5', !preview && 'opacity-60')}
          data-testid="legal-preview"
          // The API sanitises this HTML (allow-listed tags, safe links only).
          dangerouslySetInnerHTML={{ __html: preview?.html ?? '' }}
        />
      </div>
    </div>
  );
}
