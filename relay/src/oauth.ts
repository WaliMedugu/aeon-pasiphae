import type { OAuthProviderOptions } from "@cloudflare/workers-oauth-provider";
import { bearer, indexEmail, userFromToken, userIdForEmail } from "./accounts";
import { handleActive, handleAssistant, handleForget, handleStop } from "./assistant";
import { handleLearned, handleLearnedChange } from "./learn";
import { handleSpeak, handleSpeechById, handleVoice } from "./voice";
import { randomHex, safeEqual } from "./crypto";
import { hub, isAllowedRedirect, isHosted, OWNER, type Env } from "./env";
import { handleMcp } from "./mcp";
import { authorizePage, homePage, privacyPage } from "./pages";

/**
 * OAuth 2.1 (PKCE, dynamic client registration, refresh tokens) comes from
 * @cloudflare/workers-oauth-provider. Pasiphae supplies the consent step, and
 * consent always happens on the phone: no passwords exist anywhere.
 */
export function makeOAuthOptions(origin: string): OAuthProviderOptions<Env> {
  return {
    resourceMetadata: { resource: `${origin}/mcp`, resource_name: "Pasiphae" },
    apiRoute: "/mcp",
    apiHandler: { fetch: (request: Request, env: Env, ctx: ExecutionContext) => handleMcp(request, env, ctx) },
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
 * Routes the phone and app use. They don't involve OAuth (the phone proves itself
 * with its Keystore key; the app with its Supabase session), so they're served
 * before the OAuth layer.
 */
export async function handlePhoneRoutes(request: Request, env: Env, ctx: ExecutionContext): Promise<Response | null> {
  const url = new URL(request.url);
  const path = url.pathname;
  if (path === "/phone") return hub(env, url.searchParams.get("uid") || OWNER).fetch(request);
  if (path === "/device/pair" && request.method === "POST") return pair(request, env);
  if (path === "/pc/link" && request.method === "POST") return pcLink(request, env);
  if (path === "/pc/link/status" && request.method === "GET") return pcLinkStatus(url, env);
  if (path === "/pc/list" && request.method === "GET") return pcList(request, env);
  if (path === "/pc/unlink" && request.method === "POST") return pcUnlink(request, env);
  if (path === "/config" && request.method === "GET") return config(url, env);
  if (path === "/assistant" && request.method === "POST") return handleAssistant(request, env, ctx);
  if (path === "/assistant/stop" && request.method === "POST") return handleStop(request, env);
  if (path === "/assistant/active" && request.method === "GET") return handleActive(request, env);
  if (path === "/assistant/forget" && request.method === "POST") return handleForget(request, env);
  if (path === "/learned" && request.method === "GET") return handleLearned(request, env);
  if (path === "/learned" && request.method === "POST") return handleLearnedChange(request, env);
  if (path === "/voice") return handleVoice(request, env);
  if (path === "/speak" && request.method === "POST") return handleSpeak(request, env);
  if (path.startsWith("/speak/") && request.method === "GET") return handleSpeechById(path, env);
  return null;
}

/** What the app needs to sign people up: public values only. */
function config(url: URL, env: Env): Response {
  return jsonRes({
    hosted: isHosted(env),
    supabase_url: env.SUPABASE_URL ?? null,
    supabase_key: env.SUPABASE_PUBLISHABLE_KEY ?? null,
    google_client_id: env.GOOGLE_CLIENT_ID ?? null,
    mcp_url: `${url.origin}/mcp`,
    assistant: !!env.ANTHROPIC_API_KEY,
    voice: !!env.AI,
  });
}

async function handleDefault(request: Request, env: Env): Promise<Response> {
  const url = new URL(request.url);
  const path = url.pathname;

  if (path === "/" && request.method === "GET") {
    return html(homePage(isHosted(env) ? { hosted: true } : { hosted: false, ...(await hub(env).status()) }));
  }
  if (path === "/privacy" && request.method === "GET") return html(privacyPage());
  if (path === "/authorize" && request.method === "GET") return authorize(request, env);
  if (path === "/authorize/start" && request.method === "POST") return authorizeStart(request, env);
  if (path === "/authorize/status" && request.method === "GET") return authorizeStatus(url, env);
  return new Response("Not found", { status: 404 });
}

/**
 * Pair a phone with an account.
 *  - Hosted: the app sends its Supabase session; the phone joins that user's hub.
 *  - Self-hosted: the phone proves it knows PAIRING_TOKEN.
 * Either way the relay stores the phone's Keystore public key, nothing secret.
 */
async function pair(request: Request, env: Env): Promise<Response> {
  let body: any;
  try {
    body = await request.json();
  } catch {
    return jsonRes({ ok: false, error: "Send JSON." }, 400);
  }
  if (typeof body.public_key !== "string" || body.public_key.length < 80) {
    return jsonRes({ ok: false, error: "Missing public key." }, 400);
  }
  const name = String(body.name ?? "Android phone").slice(0, 80);

  const session = bearer(request);
  if (session && isHosted(env)) {
    const user = await userFromToken(env, session);
    if (!user) return jsonRes({ ok: false, error: "Your session expired. Sign in again." }, 401);
    await hub(env, user.id).pairDevice(body.public_key, name, user.id, user.email);
    await indexEmail(env, user.email, user.id);
    return jsonRes({ ok: true, user_id: user.id });
  }

  if (!env.PAIRING_TOKEN) return jsonRes({ ok: false, error: "Sign in to pair this phone." }, 401);
  if (typeof body.token !== "string" || !safeEqual(body.token, env.PAIRING_TOKEN)) {
    return jsonRes({ ok: false, error: "Wrong pairing token." }, 403);
  }
  await hub(env).pairDevice(body.public_key, name);
  return jsonRes({ ok: true, user_id: OWNER });
}

/**
 * Link a computer to an account. The computer never signs in: it names the
 * account by email, shows a two-digit number, and the phone must approve the
 * same number. The relay stores only the computer's public key.
 */
async function pcLink(request: Request, env: Env): Promise<Response> {
  let body: any;
  try {
    body = await request.json();
  } catch {
    return jsonRes({ error: "Send JSON." }, 400);
  }
  if (typeof body.public_key !== "string" || body.public_key.length < 80) return jsonRes({ error: "Missing public key." }, 400);
  const name = String(body.name ?? "Windows PC").replace(/[^\w .()'-]/g, "").trim().slice(0, 40) || "Windows PC";
  const email = String(body.email ?? "").trim().toLowerCase();
  const userId = isHosted(env) ? (email ? await userIdForEmail(env, email) : null) : OWNER;
  if (!userId) return jsonRes({ error: "No phone is signed in to Pasiphae with that email. Check the email you use in the app." }, 404);
  try {
    const r = await hub(env, userId).startPcLink(body.public_key, name);
    return jsonRes({ link: r.id, user: userId, code: r.code, online: r.online });
  } catch (e) {
    return jsonRes({ error: String((e as Error).message ?? e) }, 429);
  }
}

async function pcLinkStatus(url: URL, env: Env): Promise<Response> {
  return jsonRes(await hub(env, url.searchParams.get("u") || OWNER).finishPcLink(url.searchParams.get("id") ?? ""));
}

/** The app's list of linked computers (signed-in app only). */
async function pcList(request: Request, env: Env): Promise<Response> {
  const user = await userFromToken(env, bearer(request));
  if (!user) return jsonRes({ error: "Sign in again." }, 401);
  return jsonRes({ computers: await hub(env, user.id).computers() });
}

async function pcUnlink(request: Request, env: Env): Promise<Response> {
  const user = await userFromToken(env, bearer(request));
  if (!user) return jsonRes({ error: "Sign in again." }, 401);
  let id = "";
  try {
    id = String(((await request.json()) as { id?: unknown }).id ?? "");
  } catch {}
  if (!/^[0-9a-f]{16}$/.test(id)) return jsonRes({ error: "Which computer?" }, 400);
  await hub(env, user.id).unlinkComputer(id);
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

  if (isHosted(env)) {
    // Ask whose phone this is; the phone itself is the password.
    const ticket = randomHex(16);
    await env.OAUTH_KV.put(`pasiphae:ticket:${ticket}`, JSON.stringify({ authRequest, clientName, redirectHost }), {
      expirationTtl: 600,
    });
    return html(authorizePage({ ticket, client: clientName }));
  }

  const h = hub(env);
  const status = await h.status();
  if (!status.paired) return html(authorizePage({ error: "No phone is paired with this relay yet. Pair it in the Pasiphae app first." }), 409);
  const id = await h.createApproval(authRequest, clientName, redirectHost);
  return html(authorizePage({ approvalId: id, user: OWNER, client: clientName, online: status.online }));
}

/** Hosted sign-in, step 2: email → that person's phone shows a matching number. */
async function authorizeStart(request: Request, env: Env): Promise<Response> {
  let body: any;
  try {
    body = await request.json();
  } catch {
    return jsonRes({ error: "Send JSON." }, 400);
  }
  const raw = await env.OAUTH_KV.get(`pasiphae:ticket:${String(body.ticket ?? "")}`);
  if (!raw) return jsonRes({ error: "This sign-in expired. Start connecting again from Claude." }, 410);
  const email = String(body.email ?? "").trim().toLowerCase();
  const userId = email ? await userIdForEmail(env, email) : null;
  if (!userId) return jsonRes({ error: "No phone is signed in to Pasiphae with that email. Check the email you used in the app." }, 404);
  const { authRequest, clientName, redirectHost } = JSON.parse(raw);
  const code = String(10 + Math.floor(Math.random() * 90));
  const h = hub(env, userId);
  try {
    const id = await h.createApproval(authRequest, clientName, redirectHost, code);
    await env.OAUTH_KV.delete(`pasiphae:ticket:${String(body.ticket)}`);
    return jsonRes({ approval: id, user: userId, code, online: (await h.status()).online });
  } catch (e) {
    return jsonRes({ error: String((e as Error).message ?? e) }, 429);
  }
}

/** Polled by the sign-in page. Completes the OAuth grant once the phone approves. */
async function authorizeStatus(url: URL, env: Env): Promise<Response> {
  const id = url.searchParams.get("id") ?? "";
  const userId = url.searchParams.get("u") || OWNER;
  const taken = await hub(env, userId).takeApproval(id);
  if (taken.kind === "pending") return jsonRes({ state: "pending", online: taken.online });
  if (taken.kind === "missing") return jsonRes({ state: "expired" });
  const a = taken.approval;
  if (!a.authRequest) return jsonRes({ state: "expired" });
  if (a.state === "denied") {
    const r = new URL(a.authRequest.redirectUri);
    r.searchParams.set("error", "access_denied");
    r.searchParams.set("error_description", "Declined on the phone");
    if (a.authRequest.state) r.searchParams.set("state", a.authRequest.state);
    return jsonRes({ state: "denied", redirect: r.toString() });
  }
  const { redirectTo } = await env.OAUTH_PROVIDER.completeAuthorization({
    request: a.authRequest,
    userId,
    metadata: { client: a.client, approvedAt: Date.now() },
    scope: a.authRequest.scope.length ? a.authRequest.scope : ["phone"],
    props: { userId },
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
