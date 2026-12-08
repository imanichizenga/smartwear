'use client';

import { useState } from 'react';
import { Moon, Sun } from 'lucide-react';
import { motion } from 'motion/react';
import { useBrand } from '@/lib/brand';
import { cn } from '@/lib/cn';

export interface PushPreviewMessage {
  title: string;
  body: string;
  image?: string | null;
  /** When it arrived (defaults to "now"). */
  at?: string | null;
  platform?: 'android' | 'ios' | 'web' | 'none' | string;
}

/**
 * A phone lock screen with one rich notification — how a push actually lands (app icon, brand name, title, body,
 * big picture). Light/dark toggle; Android or iOS framing follows the message's platform.
 */
export function PushPhonePreview({ message, className, defaultDark = false }: { message: PushPreviewMessage; className?: string; defaultDark?: boolean }) {
  const brand = useBrand();
  const [dark, setDark] = useState(defaultDark);
  const ios = message.platform === 'ios';
  const when = message.at ? new Date(message.at) : new Date();
  const clock = new Intl.DateTimeFormat('en-GB', { hour: '2-digit', minute: '2-digit' }).format(when);
  const day = new Intl.DateTimeFormat('en-GB', { weekday: 'long', day: 'numeric', month: 'long' }).format(when);
  return (
    <div className={cn('flex flex-col items-center gap-3', className)}>
      <div
        className={cn(
          'relative w-[264px] overflow-hidden rounded-[34px] border-[6px] p-3 pb-10 shadow-sticky transition-colors duration-300',
          dark ? 'sw-phone-dark' : 'sw-phone-light',
        )}
        aria-label={`${ios ? 'iPhone' : 'Android'} notification preview, ${dark ? 'dark' : 'light'} mode`}
      >
        <div className={cn('mx-auto mb-5 h-5 w-20 rounded-full', ios ? 'bg-black' : 'h-3 w-3 bg-black/80')} aria-hidden />
        <div className="text-center">
          <div className="text-[11px] font-semibold opacity-70">{day}</div>
          <div className="font-display text-[52px] leading-[56px] tabular">{clock}</div>
        </div>
        <motion.div
          key={`${message.title}|${message.body}|${message.image}`}
          initial={{ y: -10, opacity: 0, scale: 0.98 }}
          animate={{ y: 0, opacity: 1, scale: 1 }}
          transition={{ type: 'spring', damping: 24, stiffness: 320 }}
          className={cn('mt-6 overflow-hidden rounded-[18px] backdrop-blur-xl', dark ? 'bg-white/12' : 'bg-white/78')}
        >
          <div className="flex items-start gap-2.5 p-3">
            {/* eslint-disable-next-line @next/next/no-img-element */}
            <img src={brand.logo(32)} alt="" className="size-7 shrink-0 rounded-[7px] bg-black object-contain" />
            <div className="min-w-0 flex-1">
              <div className="flex items-center gap-1.5 text-[11px] opacity-70">
                <span className="truncate font-semibold uppercase tracking-wide">{brand.name}</span>
                <span>· now</span>
              </div>
              <div className="mt-0.5 line-clamp-2 text-[13px] font-semibold leading-[17px]">{message.title || 'Title'}</div>
              <div className="line-clamp-3 text-[12.5px] leading-[17px] opacity-85">{message.body || 'Message'}</div>
            </div>
            {message.image && ios && (
              // eslint-disable-next-line @next/next/no-img-element
              <img src={message.image} alt="" className="size-10 shrink-0 rounded-md object-cover" />
            )}
          </div>
          {message.image && !ios && (
            // eslint-disable-next-line @next/next/no-img-element
            <img src={message.image} alt="" className="aspect-[2/1] w-full object-cover" />
          )}
        </motion.div>
      </div>
      <div className="flex rounded-full border border-hairline bg-surface p-0.5" role="group" aria-label="Preview theme">
        {([false, true] as const).map((d) => (
          <button
            key={String(d)}
            type="button"
            aria-pressed={dark === d}
            onClick={() => setDark(d)}
            className={cn('flex h-7 items-center gap-1.5 rounded-full px-3 text-[12px] font-semibold transition-colors', dark === d ? 'bg-ink text-on-ink' : 'text-muted hover:text-ink')}
          >
            {d ? <Moon className="size-3.5" strokeWidth={1.75} /> : <Sun className="size-3.5" strokeWidth={1.75} />}
            {d ? 'Dark' : 'Light'}
          </button>
        ))}
      </div>
    </div>
  );
}
