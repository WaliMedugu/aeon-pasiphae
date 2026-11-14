#!/usr/bin/env node
// End-to-end check of a Pasiphae relay, acting exactly like a Claude client:
// dynamic registration → PKCE sign-in (approved on the phone) → token →
// refresh → MCP initialize / tools/list / tools/call against the live phone.
//
//   npm run e2e                       (local: http://localhost:8787)
//   npm run e2e -- https://pasiphae-relay.you.workers.dev
//
// Read-only on the phone except the Settings batch (open, scroll, back, home).

import { createHash, randomBytes } from "node:crypto";

const base = (process.argv[2] ?? "http://localhost:8787").replace(/\/$/, "");
const redirectUri = "http://localhost:53682/callback";
const b64url = (buf) => Buffer.from(buf).toString("base64url");
const log = (...a) => console.log(...a);
const ok = (label, cond, extra = "") => {
  log(`${cond ? "✓" : "✗"} ${label}${extra ? ` · ${extra}` : ""}`);
  if (!cond) process.exitCode = 1;
  return cond;
};

async function json(res) {
  const text = await res.text();
  try {
    return JSON.parse(text);
  } catch {
    return { _text: text };
  }
}

// ── 1. register ──────────────────────────────────────────────────────────
const reg = await json(
  await fetch(`${base}/register`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({
      client_name: "Pasiphae e2e",
      redirect_uris: [redirectUri],
      grant_types: ["authorization_code", "refresh_token"],
      response_types: ["code"],
      token_endpoint_auth_method: "none",
    }),
  }),
);
if (!ok("register client", !!reg.client_id, reg.client_id)) process.exit(1);

// ── 2. authorize (PKCE) ──────────────────────────────────────────────────
const verifier = b64url(randomBytes(32));
const challenge = b64url(createHash("sha256").update(verifier).digest());
const state = b64url(randomBytes(12));
const auth = new URL(`${base}/authorize`);
auth.search = new URLSearchParams({
  response_type: "code",
  client_id: reg.client_id,
  redirect_uri: redirectUri,
  scope: "phone",
  state,
  code_challenge: challenge,
  code_challenge_method: "S256",
  resource: `${base}/mcp`,
}).toString();
const page = await (await fetch(auth)).text();
const [, approvalId, approvalUser = ""] = page.match(/let approval="([0-9a-f]+)",user="([^"]*)"/) || [];
if (!ok("authorize page asks the phone", !!approvalId, approvalId)) {
  log(page.slice(0, 400));
  process.exit(1);
}
log("  → approve the request on the phone now…");

let redirect;
for (let i = 0; i < 120 && !redirect; i++) {
  const s = await json(await fetch(`${base}/authorize/status?id=${approvalId}&u=${encodeURIComponent(approvalUser)}`));
  if (s.redirect) redirect = s.redirect;
  else if (s.state === "expired") break;
  else await new Promise((r) => setTimeout(r, 1000));
}
if (!ok("phone approved sign-in", !!redirect)) process.exit(1);
const back = new URL(redirect);
if (!ok("redirect carries a code and our state", !!back.searchParams.get("code") && back.searchParams.get("state") === state)) process.exit(1);

// ── 3. token + refresh ───────────────────────────────────────────────────
const tokenReq = (params) =>
  fetch(`${base}/token`, {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams(params).toString(),
  }).then(json);
let tok = await tokenReq({
  grant_type: "authorization_code",
  code: back.searchParams.get("code"),
  redirect_uri: redirectUri,
  client_id: reg.client_id,
  code_verifier: verifier,
  resource: `${base}/mcp`,
});
if (!ok("exchange code for tokens", !!tok.access_token, `expires_in=${tok.expires_in}`)) {
  log(tok);
  process.exit(1);
}
if (tok.refresh_token) {
  const refreshed = await tokenReq({ grant_type: "refresh_token", refresh_token: tok.refresh_token, client_id: reg.client_id, resource: `${base}/mcp` });
  ok("refresh token works", !!refreshed.access_token, refreshed.access_token ? "" : JSON.stringify(refreshed));
  if (refreshed.access_token) tok = refreshed;
}

// ── 4. MCP ───────────────────────────────────────────────────────────────
let rpcId = 0;
async function rpc(method, params, token = tok.access_token) {
  const t0 = Date.now();
  const res = await fetch(`${base}/mcp`, {
    method: "POST",
    headers: { "content-type": "application/json", accept: "application/json, text/event-stream", authorization: `Bearer ${token}` },
    body: JSON.stringify({ jsonrpc: "2.0", id: ++rpcId, method, params }),
  });
  return { status: res.status, body: await json(res), ms: Date.now() - t0 };
}
const call = async (name, args = {}) => {
  const r = await rpc("tools/call", { name, arguments: args });
  const text = r.body.result?.content?.find((c) => c.type === "text")?.text ?? JSON.stringify(r.body);
  return { ...r, text, isError: !r.body.result || !!r.body.result.isError, image: r.body.result?.content?.some((c) => c.type === "image") };
};

ok("MCP rejects a bad token", (await rpc("ping", {}, "nope")).status === 401);
const init = await rpc("initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "e2e", version: "1" } });
ok("initialize", init.body.result?.serverInfo?.name === "pasiphae", init.body.result?.protocolVersion);
const tools = await rpc("tools/list", {});
ok("tools/list", tools.body.result?.tools?.length >= 7, tools.body.result?.tools?.map((t) => t.name).join(", "));

const status = await call("phone_status");
ok("phone_status reaches the phone", !status.isError, `${status.ms} ms`);
log(indent(status.text));

const observe = await call("phone_observe");
ok("phone_observe", !observe.isError && observe.text.includes("screen "), `${observe.ms} ms${observe.image ? " · auto screenshot" : ""}`);

const act = await call("phone_act", {
  steps: [
    { open_app: { app: "com.android.settings", fresh: true }, expect: { in_app: "com.android.settings" } },
    { read: { max: 12 } },
    { scroll: { dir: "down", until: "About" } },
    { key: "back" },
    { key: "home" },
  ],
});
ok("phone_act batch in Settings", !act.isError, `${act.ms} ms round trip`);
log(indent(act.text.split("\n").slice(0, 22).join("\n")));

const apps = await call("phone_apps", { query: "set" });
ok("phone_apps", !apps.isError && /Settings/.test(apps.text), apps.text.split("\n")[0]);

const memAdd = await call("phone_memory", { action: "add", app: "com.android.settings", note: "About phone is at the bottom of the main list." });
const memGet = await call("phone_memory", { action: "get", app: "com.android.settings" });
ok("phone_memory add/get", !memAdd.isError && memGet.text.includes("About phone"));

const notes = await call("phone_notifications", { action: "list" });
ok("phone_notifications list", !!notes.body.result && (!notes.isError || /NO_NOTIFICATION_ACCESS/.test(notes.text)), notes.text.split("\n").slice(0, 3).join(" | "));

// Last, because a reused code must (and does) revoke everything issued from it.
const replay = await tokenReq({ grant_type: "authorization_code", code: back.searchParams.get("code"), redirect_uri: redirectUri, client_id: reg.client_id, code_verifier: verifier });
ok("reused authorization code is refused", !replay.access_token, replay.error);
ok("…and revokes the tokens it issued", (await rpc("ping", {})).status === 401);

log(process.exitCode ? "\nSome checks failed." : "\nAll checks passed.");

function indent(s) {
  return s
    .split("\n")
    .map((l) => `    ${l}`)
    .join("\n");
}
