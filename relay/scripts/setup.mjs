#!/usr/bin/env node
// One-command relay setup on YOUR Cloudflare account:
//   npx wrangler login     (once, opens your browser)
//   npm run setup
//
// It creates the OAuth storage (KV), deploys the Worker, generates a pairing
// token, stores it as a Worker secret, and prints:
//   - the relay URL to add in Claude as a custom connector (…/mcp)
//   - a pasiphae://pair link to open on your phone
// Re-running is safe: it reuses the KV namespace and rotates the pairing token
// (already-paired phones keep working; the token is only needed to pair).

import { execSync, spawnSync } from "node:child_process";
import { randomBytes } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const cfgPath = join(root, "wrangler.jsonc");
const isWin = process.platform === "win32";
const wrangler = (args, opts = {}) =>
  spawnSync(isWin ? "npx.cmd" : "npx", ["wrangler", ...args], { cwd: root, encoding: "utf8", shell: isWin, ...opts });

function step(msg) {
  console.log(`\n▸ ${msg}`);
}

function fail(msg, detail) {
  console.error(`\n✗ ${msg}`);
  if (detail) console.error(detail.trim());
  process.exit(1);
}

// 1. Logged in?
step("Checking your Cloudflare login");
const who = wrangler(["whoami"]);
if (/not authenticated/i.test(who.stdout + who.stderr)) fail("Not logged in. Run: npx wrangler login", "");
console.log("  logged in");

// 2. KV namespace for OAuth (create once, write its id into wrangler.jsonc).
step("OAuth storage (KV namespace)");
let cfg = readFileSync(cfgPath, "utf8");
const placeholder = "00000000000000000000000000000000";
if (cfg.includes(placeholder)) {
  const list = wrangler(["kv", "namespace", "list"]);
  let id;
  try {
    id = JSON.parse(list.stdout).find((n) => /pasiphae.*OAUTH_KV/i.test(n.title))?.id;
  } catch {
    // older wrangler prints non-JSON; fall through to create
  }
  if (!id) {
    const created = wrangler(["kv", "namespace", "create", "OAUTH_KV"]);
    id = (created.stdout.match(/[0-9a-f]{32}/) || [])[0];
    if (!id) fail("Couldn't create the KV namespace.", created.stdout + created.stderr);
  }
  cfg = cfg.replace(placeholder, id);
  writeFileSync(cfgPath, cfg);
  console.log(`  using ${id}`);
} else {
  console.log("  already configured");
}

// 3. Deploy.
step("Deploying the relay Worker");
const deploy = wrangler(["deploy"]);
const out = deploy.stdout + deploy.stderr;
if (deploy.status !== 0) fail("Deploy failed.", out);
const url = (out.match(/https:\/\/[a-z0-9.-]+\.workers\.dev/i) || [])[0];
if (!url) fail("Deployed, but couldn't find the workers.dev URL in the output.", out);
console.log(`  ${url}`);

// 4. Pairing token (secret; rotate each run).
step("Creating a pairing token");
const token = randomBytes(24).toString("base64url");
const secret = wrangler(["secret", "put", "PAIRING_TOKEN"], { input: token });
if (secret.status !== 0) fail("Couldn't store the pairing token.", secret.stdout + secret.stderr);
console.log("  stored as a Worker secret");

const pairLink = `pasiphae://pair?relay=${encodeURIComponent(url)}&token=${encodeURIComponent(token)}`;
console.log(`
────────────────────────────────────────────────────────────────────
 Pasiphae relay is live.

 1. Pair your phone. On the phone, open this link (e.g. send it to
    yourself), or in Pasiphae › Home › Pair, enter:
      Relay address:  ${url}
      Pairing token:  ${token}

    ${pairLink}

 2. Connect Claude (claude.ai › Settings › Connectors › Add custom connector):
      ${url}/mcp
    It then works in the Claude mobile app too. Approve the sign-in on your phone.

 3. Claude Code:
      claude mcp add --transport http pasiphae ${url}/mcp

 Keep the pairing token private: anyone with it can pair a phone to this relay.
 Run \`npm run setup\` again any time to rotate it.
────────────────────────────────────────────────────────────────────`);
