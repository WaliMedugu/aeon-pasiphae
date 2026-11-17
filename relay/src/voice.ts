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
  const human = await eleven(env, s.text, undefined, s.rate);
  if (human) return human;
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
  let model: string | undefined;
  let rate = 1;
  try {
    const body = (await request.json()) as { text?: unknown; speaker?: unknown; model?: unknown; rate?: unknown };
    if (typeof body.rate === "number") rate = body.rate;
    text = String(body.text ?? "").trim();
    if (typeof body.model === "string") model = body.model; // for comparing voices
    if (typeof body.speaker === "string" && SPEAKERS.has(body.speaker)) speaker = body.speaker as typeof speaker;
  } catch {}
  if (!text) return new Response("Nothing to say.", { status: 400 });
  const human = await eleven(env, text, model, rate);
  if (human) return human;
  const audio = (await env.AI.run("@cf/deepgram/aura-2-en", { text: text.slice(0, 600), speaker, encoding: "mp3" })) as unknown as ReadableStream;
  return new Response(audio, { headers: { "Content-Type": "audio/mpeg", "Cache-Control": "no-store" } });
}

/**
 * Pasiphae's human voice, when the server has an ElevenLabs key: warm, low and
 * unhurried. Streams MP3 as it's made. Returns null (and Aura-2 speaks instead)
 * if there's no key or ElevenLabs fails, so she's never silent.
 */
const ELEVEN_MODELS = new Set(["eleven_flash_v2_5", "eleven_turbo_v2_5", "eleven_multilingual_v2", "eleven_v3"]);

async function eleven(env: Env, text: string, model?: string, rate = 1): Promise<Response | null> {
  if (!env.ELEVENLABS_API_KEY) return null;
  const voice = env.ELEVENLABS_VOICE_ID || "ihycSANIrpHfhWoaq1g3"; // the voice you chose in ElevenLabs
  try {
    const res = await fetch(`https://api.elevenlabs.io/v1/text-to-speech/${encodeURIComponent(voice)}/stream?output_format=mp3_44100_128`, {
      method: "POST",
      headers: { "xi-api-key": env.ELEVENLABS_API_KEY, "Content-Type": "application/json", Accept: "audio/mpeg" },
      body: JSON.stringify({
        text: text.slice(0, 900),
        model_id: (model && ELEVEN_MODELS.has(model) ? model : env.ELEVENLABS_MODEL) || "eleven_v3",
        // Lower stability = more expressive and human; a touch of style; unhurried.
        // The voice is made at your speed, so it stays natural (speeding up the
        // audio afterwards is what makes a voice sound robotic).
        voice_settings: { stability: 0.38, similarity_boost: 0.8, style: 0.35, use_speaker_boost: true, speed: Math.min(1.2, Math.max(0.7, rate)) },
      }),
    });
    if (!res.ok || !res.body) {
      console.error("elevenlabs", res.status, (await res.text().catch(() => "")).slice(0, 200));
      return null;
    }
    return new Response(res.body, { headers: { "Content-Type": "audio/mpeg", "Cache-Control": "no-store" } });
  } catch (e) {
    console.error("elevenlabs", String(e));
    return null;
  }
}

/** Aura-2 English voices on Workers AI. */
const SPEAKERS = new Set([
  "amalthea", "andromeda", "apollo", "arcas", "aries", "asteria", "athena", "atlas", "aurora", "callista", "cora", "cordelia",
  "delia", "draco", "electra", "harmonia", "helena", "hera", "hermes", "hyperion", "iris", "janus", "juno", "jupiter", "luna",
  "mars", "minerva", "neptune", "odysseus", "ophelia", "orion", "orpheus", "pandora", "phoebe", "pluto", "saturn", "thalia",
  "theia", "vesta", "zeus",
]);
