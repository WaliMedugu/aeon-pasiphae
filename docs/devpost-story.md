## Inspiration

Phones hold most of daily life, but using one still depends on seeing the screen and having time to tap through it.
Blind and low-vision people have to work through apps one element at a time. Busy people miss deadlines because the
reminder, the reply and the follow-up each live in a different app. AI assistants can only reach the services that
someone has built an integration for. We wanted an assistant that simply uses the phone, the way a helper sitting next
to you would.

## What it does

Pasiphae is a hands-free AI agent for Android, with a Windows companion.

- Sign in with Google. No Claude account or subscription is needed for the built-in assistant (free beta, with a daily limit).
- Say "Hey Pasiphae", use the assistant shortcut, or type what you want.
- It opens apps, reads the screen, taps, types and scrolls until the task is done.
- It answers out loud, so you can get a result without looking at the screen.
- It works through the screen, so it reaches apps that have no API and no MCP server.
- Builders can connect their own agent to it over MCP.

**Who it helps:** it is designed to give blind and low-vision people a way to ask for something and hear the result
(we have not yet tested it with blind users), and to help busy people check tasks, add reminders and answer messages
before things slip.

## How we built it

- **Android app:** Flutter control panel over a Kotlin core that uses Android's Accessibility service to read the screen
  as numbered text and act on it.
- **Batched actions:** the assistant sends a whole plan (open, tap, type, expect) in one call, with guards that stop
  the batch if the screen is not what it expected.
- **Relay:** a Cloudflare Worker with Durable Objects holds the device's WebSocket, handles sign-in and serves the MCP endpoint.
- **AI:** Anthropic Claude, routed by request size: a small model for quick actions and a larger one for multi-step jobs.
- **Voice:** Deepgram models on Cloudflare Workers AI for speech in and out (ElevenLabs optional), and sherpa-onnx
  for on-device wake-word detection.
- **Accounts:** Supabase with Google sign-in.
- **Windows:** a C# app that gives the assistant the same abilities on a PC.

Development was AI-assisted (Claude Code).

## Safety

An agent that can tap anything needs limits that the model cannot talk its way past, so they are enforced on the device:
a Pause button, per-app trust levels, approval prompts for sends, no typing into password fields, blocked password
managers, protection against sending the same message twice, and an activity log. Text on the screen is treated as
untrusted data, never as instructions.

## Challenges we ran into

- The wake-word model's mobile export crashed its encoder; the standard export fixed it, and the wake word now runs in
  its own process with a crash-loop guard.
- Android's release shrinker removed classes the wake-word library reads by name, which only broke release builds.
- The assistant could hang when it wrote to its response stream before returning it.
- Deciding when a request is simple enough for a small, fast model without letting risky actions take that path.

## What we are proud of

You can speak a request and have it carried out across real apps, with no integration written for any of them, while
the person holding the phone stays in control.

## What we learned

Speed comes from fewer model turns more than faster taps. Safety rules belong on the device. Spoken replies have to be
short: one sentence people can act on.

## What is next

Testing with blind and low-vision users, better support for screen readers, and easier installation.

## Limits today

Android and Windows only. The Android app is installed from an APK and is not on Google Play. The built-in assistant
needs an internet connection and has a daily request limit. It will not unlock a locked phone.
