import type { OAuthProviderOptions } from "@cloudflare/workers-oauth-provider";
import { safeEqual } from "./crypto";
import { hub, isAllowedRedirect, OWNER, type Env } from "./env";
import { handleMcp } from "./mcp";
import { authorizePage, homePage } from "./pages";

/**
 * OAuth 2.1 (PKCE, dynamic client registration, refresh tokens) is handled by
 * @cloudflare/workers-oauth-provider. Pasiphae only supplies the consent step,
 * and consent happens on the phone: no passwords exist anywhere.
 */
export function makeOAuthOptions(origin: string): OAuthProviderOptions<Env> {
  return {
  resourceMetadata: { resource: `${origin}/mcp`, resource_name: "Pasiphae" },
  apiRoute: "/mcp",
  apiHandler: { fetch: (request: Request, env: Env) => handleMcp(request, env) },
  defaultHandler: { fetch: (request: Request, env: Env) => handleDefault(request, env) },
  authorizeEndpoint: "/authorize",
  tokenEndpoint: "/token",
  clientRegistrationEndpoint: "/register",
  scopesSupported: ["phone"],
  accessTokenTTL: 24 * 3600,
  refreshTokenTTL: 180 * 24 * 3600,
  // Only Claude's own callback and local clients (Claude Code) may register.
  clientRegistrationCallback: ({ clientMetadata }) => {
    const uris = clientMetadata.redirect_uris;
    if (!Array.isArray(uris) || uris.length === 0 || !uris.every((u) => typeof u === "string" && isAllowedRedirect(u))) {
      return { description: "Pasiphae only accepts Claude (claude.ai / claude.com) and local loopback redirect URIs." };
    }
  },
  };
}

/** For OAuth helper calls (list/revoke grants) that don't depend on the public URL. */
export const helperOAuthOptions = makeOAuthOptions("https://pasiphae.invalid");

/**
 * Routes the phone uses. They don't involve OAuth (the phone proves itself with
 * its Keystore key), so they're served before the OAuth layer.
 */
export async function handlePhoneRoutes(request: Request, env: Env): Promise<Response | null> {
  const path = new URL(request.url).pathname;
  if (path === "/phone") return hub(env).fetch(request);
  if (path === "/device/pair" && request.method === "POST") return pair(request, env);
  return null;
}

async function handleDefault(request: Request, env: Env): Promise<Response> {
  const url = new URL(request.url);
  const path = url.pathname;

  if (path === "/" && request.method === "GET") {
    return html(homePage(await hub(env).status()));
  }

  if (path === "/authorize" && request.method === "GET") return authorize(request, env);

  if (path === "/authorize/status" && request.method === "GET") return authorizeStatus(url, env);

  return new Response("Not found", { status: 404 });
}

/** Pair a phone: proves knowledge of PAIRING_TOKEN, registers the phone's Keystore public key. */
async function pair(request: Request, env: Env): Promise<Response> {
  if (!env.PAIRING_TOKEN) return jsonRes({ ok: false, error: "PAIRING_TOKEN is not set on the relay." }, 500);
  let body: any;
  try {
    body = await request.json();
  } catch {
    return jsonRes({ ok: false, error: "Send JSON." }, 400);
  }
  if (typeof body.token !== "string" || !safeEqual(body.token, env.PAIRING_TOKEN)) {
    return jsonRes({ ok: false, error: "Wrong pairing token." }, 403);
  }
  if (typeof body.public_key !== "string" || body.public_key.length < 80) {
    return jsonRes({ ok: false, error: "Missing public key." }, 400);
  }
  await hub(env).pairDevice(body.public_key, String(body.name ?? "Android phone").slice(0, 80));
  return jsonRes({ ok: true });
}

async function authorize(request: Request, env: Env): Promise<Response> {
  let authRequest;
  try {
    authRequest = await env.OAUTH_PROVIDER.parseAuthRequest(request);
  } catch (e) {
    return html(authorizePage({ error: `Invalid sign-in request: ${String((e as Error).message ?? e)}` }), 400);
  }
  const client = await env.OAUTH_PROVIDER.lookupClient(authRequest.clientId);
  if (!client || !isAllowedRedirect(authRequest.redirectUri)) {
    return html(authorizePage({ error: "This app isn't allowed to connect to Pasiphae." }), 400);
  }
  const redirectHost = new URL(authRequest.redirectUri).host;
  const clientName = client.clientName ?? redirectHost;
  const h = hub(env);
  const status = await h.status();
  if (!status.paired) return html(authorizePage({ error: "No phone is paired with this relay yet. Pair it in the Pasiphae app first." }), 409);
  const id = await h.createApproval(authRequest, clientName, redirectHost);
  return html(authorizePage({ approvalId: id, client: clientName, online: status.online }));
}

/** Polled by the authorize page. Completes the OAuth grant once the phone approves. */
async function authorizeStatus(url: URL, env: Env): Promise<Response> {
  const id = url.searchParams.get("id") ?? "";
  const taken = await hub(env).takeApproval(id);
  if (taken.kind === "pending") return jsonRes({ state: "pending", online: taken.online });
  if (taken.kind === "missing") return jsonRes({ state: "expired" });
  const a = taken.approval;
  if (a.state === "denied") {
    const r = new URL(a.authRequest.redirectUri);
    r.searchParams.set("error", "access_denied");
    r.searchParams.set("error_description", "Declined on the phone");
    if (a.authRequest.state) r.searchParams.set("state", a.authRequest.state);
    return jsonRes({ state: "denied", redirect: r.toString() });
  }
  const { redirectTo } = await env.OAUTH_PROVIDER.completeAuthorization({
    request: a.authRequest,
    userId: OWNER,
    metadata: { client: a.client, approvedAt: Date.now() },
    scope: a.authRequest.scope.length ? a.authRequest.scope : ["phone"],
    props: { userId: OWNER },
  });
  return jsonRes({ state: "approved", redirect: redirectTo });
}

function html(body: string, status = 200): Response {
  return new Response(body, {
    status,
    headers: {
      "Content-Type": "text/html; charset=utf-8",
      "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; connect-src 'self'",
      "X-Frame-Options": "DENY",
      "Referrer-Policy": "no-referrer",
    },
  });
}

function jsonRes(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json", "Cache-Control": "no-store" } });
}
