import type { OAuthHelpers } from "@cloudflare/workers-oauth-provider";
import type { PhoneHub } from "./hub";

export interface Env {
  OAUTH_KV: KVNamespace;
  PHONE_HUB: DurableObjectNamespace<PhoneHub>;
  /** Secret that authorizes pairing a phone. Set by `npm run setup`; `.dev.vars` locally. */
  PAIRING_TOKEN: string;
  /** Injected by OAuthProvider into handlers it calls. */
  OAUTH_PROVIDER: OAuthHelpers;
}

/** Single-owner relay: every grant and the phone belong to this user id. */
export const OWNER = "owner";

export function hub(env: Env) {
  return env.PHONE_HUB.get(env.PHONE_HUB.idFromName(OWNER));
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
