# Pasiphae

**A hands-free AI agent for your phone. Sign in, say what you need, and it gets done on screen.**

Pasiphae uses your Android phone the way a person would: it opens apps, reads what's there, taps, types and
replies, then tells you what happened out loud. No Claude account or subscription is needed: sign in with Google and
use the built-in assistant (free beta, with a daily limit). A Windows companion app brings the same idea to a PC.

## Who it's for

- **Blind and low-vision people.** Ask by voice and hear the answer, while Pasiphae does the finding and tapping.
  It is designed for hands-free use; we have not yet tested it with blind users.
- **Busy people.** Check tasks, add reminders, answer messages and follow things up before deadlines slip.
- **Builders.** Pasiphae is also an MCP server for your own agent (Claude on web, mobile or Claude Code).
  It works through the screen, so one connection reaches apps that have no API or MCP server of their own.

## How it works

```
You (voice or text) ──▶ Pasiphae assistant ─┐
                                            ├──▶ relay (Cloudflare Worker) ◀──WebSocket── your phone / PC
Your own AI agent ──────HTTPS/MCP───────────┘
```

- The screen is read as numbered lines of text, and a whole plan of taps and typing runs in one batch.
- Say **"Hey Pasiphae"** (wake word detected on the phone) or use the assistant shortcut.
- Replies are spoken back.
- Safety rules are enforced on the device: a Pause button, per-app trust levels, approval prompts for sends,
  no typing into password fields, and an activity log.

## AI and other technology

| Part | Uses |
|---|---|
| Built-in assistant | Anthropic Claude (a small model for quick requests, a larger one for multi-step jobs) |
| Voice input and speech | Deepgram models on Cloudflare Workers AI; ElevenLabs optionally for speech |
| Wake word | sherpa-onnx keyword spotting, on the phone |
| App | Flutter and Kotlin (Android), C# (Windows) |
| Backend | Cloudflare Workers and Durable Objects, Supabase sign-in |

Development was AI-assisted (Claude Code).

## Limits today

- Android and Windows only. The Android app is installed from an APK; it is not on Google Play.
- The built-in assistant needs an internet connection and has a daily request limit.
- It will not unlock a locked phone, and it blocks password managers.

Design and reasoning: [docs/DESIGN.md](docs/DESIGN.md).

---

## Set up (about 10 minutes, once)

### 1. Install the app on your phone

Phone: Settings › About phone › tap *Build number* 7× → Developer options › **USB debugging** on. Connect it, then:

```bash
adb install -r dist/Pasiphae.apk
```

(Or from source: `cd app && flutter run --release`.)

Open **Pasiphae**. The Home screen walks you through:

1. **Turn on Pasiphae.** Settings › Accessibility › Installed apps › Pasiphae › On. If the switch is greyed out:
   App info › ⋮ › *Allow restricted settings*, then try again.
2. **Allow notifications** (Pause button and approvals).
3. **Stay reachable.** Allow ignoring battery optimization. On Samsung, also App info › Battery › **Unrestricted**.
4. **Notification access** (recommended): Claude can read and reply to messages without opening apps.

### 2. Deploy your relay (your free Cloudflare account)

```bash
cd relay
npm install
npx wrangler login
npm run setup
```

`setup` deploys the relay and prints your **relay address**, a **pairing token**, and a `pasiphae://pair?...` link.

### 3. Pair the phone

Open the printed `pasiphae://pair?...` link on the phone (send it to yourself), or in Pasiphae › Home › **Pair** paste
the address and token. Pasiphae shows which relay it's pairing with, and you confirm.

### 4. Connect Claude

- **claude.ai** › Settings › Connectors › *Add custom connector* › `https://<your-relay>/mcp`.
  Your phone shows **"Allow Claude to use this phone?"** → Approve (fingerprint/PIN).
  The connector then also works in the **Claude mobile app**.
  In the connector's settings, allow Pasiphae's tools to run without asking each time, or Claude will stop for your OK at every step.
- **Claude Code**: `claude mcp add --transport http pasiphae https://<your-relay>/mcp`

Then just ask: *"On my phone, check WhatsApp for chats I haven't replied to and draft replies."*

---

## Hosted mode: accounts and the built-in assistant

The same relay can serve many people. Set two public values and it switches from
"one owner, pairing token" to "anyone can sign up":

| Setting | What it does |
|---|---|
| `SUPABASE_URL`, `SUPABASE_PUBLISHABLE_KEY` (vars) | Accounts on. People sign in in the app with Google (one tap); the phone joins their account. |
| `GOOGLE_CLIENT_ID` (var) | One-tap "Continue with Google" in the app (Google's own account sheet, no browser). Needs Google turned on in Supabase with this client ID. |
| `ANTHROPIC_API_KEY` (secret) | Turns on **Ask**, the built-in assistant, for people without their own Claude. |
| `ASSISTANT_MODEL` / `ASSISTANT_EFFORT` / `ASSISTANT_DAILY_LIMIT` | Defaults: `claude-sonnet-5-5`, `low`, `40` requests per person per day. |

Set the API key yourself: `npx wrangler secret put ANTHROPIC_API_KEY` (it never goes in a file).

Sign-in is Google only (Supabase's Email provider is off). In Google Cloud, create a Web and
an Android OAuth client (package name + release SHA-1) and publish the consent screen; in
Supabase, enable Google with the web client ID (no secret needed for native sign-in).

What changes for people:

- **Setup is one flow in the app:** Welcome › Continue with Google › three permission taps › choose the brain. No relay, no tokens, no links.
- **Their own Claude:** paste `https://<relay>/mcp` as a custom connector. The sign-in page asks for their email, shows a
  2-digit number, and their phone asks them to approve only if the numbers match.
- **Ask tab:** type what you want; the assistant uses the same phone tools Claude gets over MCP and streams each step.
  Stop closes the connection and the run ends before its next action. Replies arrive as a notification if you left the app.

The app reads `/config` from the relay to learn which of these are on; without them it behaves exactly as before.

## Your controls (all on the phone)

| | |
|---|---|
| **Pause** | Big button on Home, *Pause* in the Pasiphae notification, or **volume-down ×3** from anywhere. Stops even a batch in progress. |
| **Apps** | Per app: *Trusted* (sends freely) · *Ask me* (sends need your OK on the phone) · *Read only* · *Blocked*. Default: Ask me. Password managers, authenticators and Claude itself are always blocked. |
| **Approvals** | Sign-ins and sends in "Ask me" apps pop up on the phone; approving needs your fingerprint/face/PIN. |
| **Activity** | Every step Claude took, kept only on the phone. |
| **Connected Claude apps** | Settings › Show › Revoke any of them. |
| **About you** | Notes Claude reads before writing as you (how you write, names, sign-offs). |
| **Purple border** | Means Claude is acting right now. |

Built-in protections: never types into password fields, refuses to resend the same message within 2 minutes,
paces sends like a person (1–2.5 s apart), max 10 sends per app per minute, treats all screen text as untrusted.

---

## What Claude gets

`phone_act` (batched steps with guards: open apps/links, tap, type, scroll-until, read whole lists, swipe, wait),
`phone_observe` (screen as numbered text; auto-screenshot only when there's no text), `phone_notifications`
(list/reply/open/dismiss), `phone_apps`, `phone_memory`, `phone_status`, `phone_result`.

## Without the cloud (USB)

With the phone on USB, Claude Code sessions opened in this folder can use the phone directly through `.mcp.json`
(no relay needed). Developer CLI: `dart run tools/devcli/bin/pasiphae.dart status | observe | act | bench`.

## Design

The app's "Orbit" look: Pasiphae is a moon of Jupiter. The moon on Home *is* the status: a full moon slowly
orbited by a mint satellite (Claude) when ready, a fast comet-tailed orbit while Claude is acting, an amber
crescent eclipse when paused, and a cold, dashed orbit when switched off. Deep-space canvas, frosted glass, one
violet accent, plain-English activity ("Tapped “Send” in WhatsApp"). If you turn animations off in Android's
settings, the moon holds still.

## Known limitations

- **Locked phone:** Pasiphae can't unlock a PIN/biometric lock (deliberately). Claude will say the phone is locked.
- **Enter key on Android 11–12:** some keyboards (Gboard without a screen reader) hide their keys from
  accessibility, so "press Enter" can fail there; Claude then taps the app's Send button instead. Android 13+
  uses the official input API and isn't affected.
- **Volume-down ×3 kill switch:** didn't trigger on the Android 12 emulator (Android didn't pass the key to
  Pasiphae). Test it once on your phone; Pause on Home and in the notification always work.
- **Google Play:** not allowed for this kind of app (AI-driven Accessibility). Install the APK directly.
- **Protected screens** (Accessibility settings) are hidden from Pasiphae by Android. That's intentional.

## Tips

- Developer options › animation scales **0.5×** makes every step faster (your choice; Pasiphae never changes it).
- Some protected screens (Accessibility settings) are hidden from Pasiphae by Android. That's by design.
- Pasiphae can't unlock a phone with a PIN. If the phone is locked, Claude will tell you.

## Layout

| Path | What |
|---|---|
| `app/` | Flutter control panel + Kotlin core (`android/app/src/main/kotlin/.../core/`) |
| `relay/` | Cloudflare Worker: MCP endpoint, OAuth (approved on the phone), phone hub |
| `tools/devcli/` | USB MCP server and benchmarks |
| `docs/DESIGN.md` | Architecture, speed model, safety, results |
| `dist/` | Built APKs |
