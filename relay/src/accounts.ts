// Pasiphae accounts are Supabase Auth users (Google or 6-digit email code).
// The relay never sees passwords: it only checks a Supabase access token by
// asking Supabase who it belongs to.

import type { Env } from "./env";

export interface AccountUser {
  id: string;
  email: string;
}

const cache = new Map<string, { user: AccountUser; until: number }>();

/** Returns the signed-in user for a Supabase access token, or null. */
export async function userFromToken(env: Env, token: string | null | undefined): Promise<AccountUser | null> {
  if (!token || !env.SUPABASE_URL || !env.SUPABASE_PUBLISHABLE_KEY) return null;
  const hit = cache.get(token);
  if (hit && hit.until > Date.now()) return hit.user;
  const res = await fetch(`${env.SUPABASE_URL}/auth/v1/user`, {
    headers: { apikey: env.SUPABASE_PUBLISHABLE_KEY, Authorization: `Bearer ${token}` },
  });
  if (!res.ok) return null;
  const body = (await res.json()) as { id?: string; email?: string };
  if (!body.id) return null;
  const user = { id: body.id, email: (body.email ?? "").toLowerCase() };
  cache.set(token, { user, until: Date.now() + 5 * 60_000 });
  if (cache.size > 2000) cache.clear();
  return user;
}

export function bearer(request: Request): string | null {
  const h = request.headers.get("Authorization") ?? "";
  return h.startsWith("Bearer ") ? h.slice(7).trim() : null;
}

// ── email → user index, so a web sign-in can find the right phone ──

const EMAIL_KEY = (email: string) => `pasiphae:email:${email.trim().toLowerCase()}`;

export async function indexEmail(env: Env, email: string, userId: string): Promise<void> {
  if (email) await env.OAUTH_KV.put(EMAIL_KEY(email), userId);
}

export async function userIdForEmail(env: Env, email: string): Promise<string | null> {
  return env.OAUTH_KV.get(EMAIL_KEY(email));
}
