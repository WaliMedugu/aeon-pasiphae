import type { OAuthHelpers } from "@cloudflare/workers-oauth-provider";
import type { PhoneHub } from "./hub";

export interface Env {
  OAUTH_KV: KVNamespace;
  PHONE_HUB: DurableObjectNamespace<PhoneHub>;
  /** Workers AI: Deepgram Flux for voice input. */
  AI?: Ai;
  /** Injected by OAuthProvider into handlers it calls. */
  OAUTH_PROVIDER: OAuthHelpers;

  // ── Hosted (multi-user) mode: set these and anyone can sign up ──
  /** e.g. https://abcd.supabase.co */
  SUPABASE_URL?: string;
  /** Publishable (anon) key: safe to expose, the app needs it too. */
  SUPABASE_PUBLISHABLE_KEY?: string;
  /** Google web client ID (public): the app's native Google sign-in asks for tokens for it. */
  GOOGLE_CLIENT_ID?: string;

  // ── Built-in Pasiphae Assistant ──
  /** Secret. Enables the in-app assistant (Claude API, billed to Pasiphae). */
  ANTHROPIC_API_KEY?: string;
  ASSISTANT_MODEL?: string;
  /** low (default, fastest) / medium / high. */
  ASSISTANT_EFFORT?: string;
  /** The small model: quick requests, and the notes Pasiphae writes for itself. Default claude-haiku-5-5. */
  ASSISTANT_FAST_MODEL?: string;
  /** Free-beta cap on assistant requests per user per day. */
  ASSISTANT_DAILY_LIMIT?: string;
  /** Secret. Pasiphae's human voice (ElevenLabs). Without it, Deepgram Aura-2 speaks. */
  ELEVENLABS_API_KEY?: string;
  /** Which ElevenLabs voice (default: the one chosen in ElevenLabs, ihycSANIrpHfhWoaq1g3). */
  ELEVENLABS_VOICE_ID?: string;
  /** eleven_v3 (most human, default), eleven_multilingual_v2, or eleven_flash_v2_5 (fastest, flatter). */
  ELEVENLABS_MODEL?: string;
  /** Comma-separated emails with no assistant daily cap (secret). */
  UNLIMITED_EMAILS?: string;

  // ── Self-hosted single-owner mode (no accounts) ──
  /** Secret that authorizes pairing a phone. Set by `npm run setup`; `.dev.vars` locally. */
  PAIRING_TOKEN?: string;
}

/** Single-owner mode: every grant and the phone belong to this id. */
export const OWNER = "owner";

/** Hosted mode = accounts enabled (Supabase configured). */
export function isHosted(env: Env): boolean {
  return !!(env.SUPABASE_URL && env.SUPABASE_PUBLISHABLE_KEY);
}

/** Each user's phone lives in its own PhoneHub, fully isolated from everyone else's. */
export function hub(env: Env, userId: string = OWNER) {
  return env.PHONE_HUB.get(env.PHONE_HUB.idFromName(userId));
}

/** Where Claude clients may be sent back to after sign-in. Everything else is refused. */
export function isAllowedRedirect(uri: string): boolean {
  let u: URL;
  try {
    u = new URL(uri);
  } catch {
    return false;
  }
  if (u.protocol === "https:" && (u.host === "claude.ai" || u.host === "claude.com")) {
    return u.pathname === "/api/mcp/auth_callback";
  }
  // Claude Code and other local MCP clients use a loopback callback.
  if (u.protocol === "http:" && (u.hostname === "localhost" || u.hostname === "127.0.0.1")) return true;
  return false;
}
