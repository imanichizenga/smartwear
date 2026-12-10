import { execFileSync } from 'node:child_process';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import type { BrowserContext } from '@playwright/test';

const API_DIR = resolve(dirname(fileURLToPath(import.meta.url)), '../../api');
export const ADMIN_URL = process.env.ADMIN_URL ?? 'http://localhost:3000';

/**
 * Dev/e2e only: mints an admin cookie session (2FA already passed) for the first super admin, straight from the
 * API's database — the same way `simulate_delivery` does. Needs DATABASE_URL (and the seed) in the environment.
 */
export function djangoShell(code: string): string {
  return execFileSync('uv', ['run', 'python', 'manage.py', 'shell', '-c', code], { cwd: API_DIR, env: { ...process.env, NODE_ENV: 'development' }, encoding: 'utf8' });
}

export function mintAdminSession(): string {
  const code = [
    'from accounts.admin_auth import create_session',
    'from accounts.models import AdminUser',
    'a = AdminUser.objects.filter(is_active=True, role__key="SUPER_ADMIN").order_by("created_at").first()',
    'R = type("R", (), {"headers": {"User-Agent": "playwright"}, "META": {"REMOTE_ADDR": "127.0.0.1"}})',
    'print("SESSION=" + create_session(a, R(), mfa_passed=True)[1])',
  ].join('\n');
  const out = djangoShell(code);
  const m = /SESSION=(\S+)/.exec(out);
  if (!m) throw new Error(`No admin session minted:\n${out}`);
  return m[1]!;
}

export async function signInWithSession(ctx: BrowserContext, theme: 'light' | 'dark' = 'light') {
  await ctx.addCookies([
    { name: 'sw_admin', value: mintAdminSession(), url: ADMIN_URL },
    { name: 'sw_theme', value: theme, url: ADMIN_URL },
  ]);
}
