// Pasiphae accounts are Supabase Auth users (Google or 6-digit email code).
// The relay never sees passwords: it only checks a Supabase access token by
// asking Supabase who it belongs to.

import { hub, type Env } from "./env";

export interface AccountUser {
  id: string;
  email: string;
}

const cache = new Map<string, { user: AccountUser; until: number }>();

/** Returns the signed-in user for a Supabase access token, or null. */
export async function userFromToken(env: Env, token: string | null | undefined): Promise<AccountUser | null> {
  if (!token) return null;
  if (token.startsWith(PC_PREFIX)) return userFromComputer(env, token);
  if (!env.SUPABASE_URL || !env.SUPABASE_PUBLISHABLE_KEY) return null;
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

const PC_PREFIX = "pcd.";

/**
 * A linked computer has no sign-in of its own: it proves itself with its key.
 * Its token is "pcd.<user>.<computer>.<unix seconds>.<signature>", where the
 * signature covers "<user>.<computer>.<seconds>" and is only good for about 15 minutes (computer clocks drift).
 */
async function userFromComputer(env: Env, token: string): Promise<AccountUser | null> {
  const [, userId, device, ts, ...rest] = token.split(".");
  const sig = rest.join(".");
  if (!userId || !/^[0-9a-f]{16}$/.test(device ?? "") || !/^\d{9,11}$/.test(ts ?? "") || !sig) return null;
  // Computer clocks drift by minutes; the pass travels only over TLS, so allow a quarter of an hour.
  if (Math.abs(Date.now() / 1000 - Number(ts)) > 900) return null;
  const email = await hub(env, userId).verifyComputer(device, `${userId}.${device}.${ts}`, sig);
  return email === null ? null : { id: userId, email };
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
