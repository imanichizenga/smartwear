'use client';

import { Checkbox } from '@/components/ui/primitives';

/** Extra stores a rider takes jobs from. The home store is always included and can't be unticked here. */
export function StorePicker({ stores, home, value, onChange }: { stores: { id: string; name: string; area?: string | null }[]; home: string; value: string[]; onChange: (v: string[]) => void }) {
  return (
    <div>
      <div className="mb-1 text-[13px] font-semibold">Takes jobs from <span className="font-normal text-subtle">Optional</span></div>
      <p className="mb-3 text-xs text-muted">A rider can serve several stores. Each order is offered to riders of its own store first, then riders of the next closest store, and so on. Riders with no store get offers last.</p>
      <div className="grid gap-2 sm:grid-cols-2">
        {stores.map((s) => (
          <label key={s.id} htmlFor={`store-${s.id}`} className="flex cursor-pointer items-center gap-2.5 rounded-sm border border-hairline px-3 py-2.5 text-[13px] hover:border-ink/30">
            <Checkbox
              id={`store-${s.id}`}
              checked={s.id === home || value.includes(s.id)}
              onCheckedChange={(on) => { if (s.id !== home) onChange(on ? [...value, s.id] : value.filter((x) => x !== s.id)); }}
              label={s.name}
            />
            <span className="min-w-0 flex-1">{s.name}{s.area ? <span className="text-muted"> · {s.area}</span> : null}</span>
            {s.id === home && <span className="text-xs font-semibold text-muted">Home</span>}
          </label>
        ))}
      </div>
    </div>
  );
}
