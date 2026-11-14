// Voice input: the app streams microphone audio here (16 kHz 16-bit mono PCM)
// and gets words back live. Deepgram Flux (on Workers AI) does the listening:
// accurate transcripts every ~250 ms and built-in end-of-turn detection, so it
// knows when you've finished a thought, not just when you paused.

import { bearer, userFromToken } from "./accounts";
import { hub, type Env } from "./env";

/** One take is a spoken request, not a meeting. */
const MAX_TAKE_MS = 90_000;

export async function handleVoice(request: Request, env: Env): Promise<Response> {
  if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") return new Response("Expected a WebSocket", { status: 426 });
  if (!env.AI) return new Response("Voice isn't enabled on this server.", { status: 503 });
  const user = await userFromToken(env, bearer(request));
  if (!user) return new Response("Sign in again.", { status: 401 });

  // Flux end-of-turn: the most certainty it allows, so a thinking pause doesn't
  // end your turn; still ends 4 s after you stop if it can't tell.
  const ai = (await env.AI.run(
    "@cf/deepgram/flux",
    { encoding: "linear16", sample_rate: "16000", eot_threshold: "0.9", eot_timeout_ms: "4000", keyterm: "Pasiphae" },
    { websocket: true },
  )) as unknown as Response;
  const flux = ai.webSocket;
  if (!flux) return new Response("Voice service unavailable.", { status: 502 });
  flux.accept();

  const pair = new WebSocketPair();
  const [client, server] = [pair[0], pair[1]];
  server.accept();

  let open = true;
  const closeBoth = (code = 1000, reason = "done") => {
    if (!open) return;
    open = false;
    try { server.close(code, reason); } catch {}
    try { flux.close(1000, "done"); } catch {}
  };

  server.addEventListener("message", (e) => {
    if (!open) return;
    // Audio frames go straight through; the app's "CloseStream" ends the take.
    try { flux.send(e.data); } catch { closeBoth(1011, "voice service dropped"); }
  });
  flux.addEventListener("message", (e) => {
    if (!open) return;
    try { server.send(typeof e.data === "string" ? e.data : (e.data as ArrayBuffer)); } catch { closeBoth(); }
  });
  server.addEventListener("close", () => closeBoth());
  flux.addEventListener("close", () => closeBoth());
  flux.addEventListener("error", () => closeBoth(1011, "voice service error"));
  setTimeout(() => closeBoth(1000, "take too long"), MAX_TAKE_MS);

  return new Response(null, { status: 101, webSocket: client });
}

/** A prepared answer, streamed as it's synthesized (the phone starts playing at once). */
export async function handleSpeechById(path: string, env: Env): Promise<Response> {
  if (!env.AI) return new Response("Voice isn't enabled on this server.", { status: 503 });
  const [, , uid, sid] = path.split("/");
  if (!uid || !sid) return new Response("Not found", { status: 404 });
  const s = await hub(env, decodeURIComponent(uid)).takeSpeech(sid);
  if (!s) return new Response("Gone", { status: 410 });
  const speaker = (SPEAKERS.has(s.voice) ? s.voice : "luna") as Ai_Cf_Deepgram_Aura_2_En_Input["speaker"];
  const audio = (await env.AI.run("@cf/deepgram/aura-2-en", { text: s.text.slice(0, 600), speaker, encoding: "mp3" })) as unknown as ReadableStream;
  return new Response(audio, { headers: { "Content-Type": "audio/mpeg", "Cache-Control": "no-store" } });
}

/** Pasiphae's voice: Deepgram Aura-2 ("luna") reads a reply aloud. Text in, MP3 out. */
export async function handleSpeak(request: Request, env: Env): Promise<Response> {
  if (!env.AI) return new Response("Voice isn't enabled on this server.", { status: 503 });
  const user = await userFromToken(env, bearer(request));
  if (!user) return new Response("Sign in again.", { status: 401 });
  let text = "";
  let speaker = "luna" as Ai_Cf_Deepgram_Aura_2_En_Input["speaker"];
  try {
    const body = (await request.json()) as { text?: unknown; speaker?: unknown };
    text = String(body.text ?? "").trim();
    if (typeof body.speaker === "string" && SPEAKERS.has(body.speaker)) speaker = body.speaker as typeof speaker;
  } catch {}
  if (!text) return new Response("Nothing to say.", { status: 400 });
  const audio = (await env.AI.run("@cf/deepgram/aura-2-en", { text: text.slice(0, 600), speaker, encoding: "mp3" })) as unknown as ReadableStream;
  return new Response(audio, { headers: { "Content-Type": "audio/mpeg", "Cache-Control": "no-store" } });
}

/** Aura-2 English voices on Workers AI. */
const SPEAKERS = new Set([
  "amalthea", "andromeda", "apollo", "arcas", "aries", "asteria", "athena", "atlas", "aurora", "callista", "cora", "cordelia",
  "delia", "draco", "electra", "harmonia", "helena", "hera", "hermes", "hyperion", "iris", "janus", "juno", "jupiter", "luna",
  "mars", "minerva", "neptune", "odysseus", "ophelia", "orion", "orpheus", "pandora", "phoebe", "pluto", "saturn", "thalia",
  "theia", "vesta", "zeus",
]);
