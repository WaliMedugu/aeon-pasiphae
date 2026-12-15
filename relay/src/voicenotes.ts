// Voice notes: the phone hands over the audio WhatsApp saved, and the relay turns
// it into words. The audio never goes to the AI model, only the transcript, so
// a voice note costs about as much context as a text message.

import type { Env, hub } from "./env";
import type { RunOutcome } from "./hub";
import type { ToolResult } from "./mcp";

type Note = { id: string; app: string; at: number; seconds?: number; bytes: number; sent?: boolean };

/** More than this per call and the answer gets long and slow; ask again for older ones. */
const MAX_TRANSCRIBE = 5;

export async function voiceNotesTool(env: Env, h: ReturnType<typeof hub>, args: Record<string, any>): Promise<ToolResult> {
  if (!env.AI) return err("Voice notes need Workers AI, which isn't enabled on this server.");

  const listed = await call(h, { action: "list", count: Math.min(30, Math.max(1, Number(args.count) || 1)) });
  if ("error" in listed) return err(listed.error);
  const notes = (listed.result.notes ?? []) as Note[];
  if (!notes.length) return text("No voice notes are saved on the phone (WhatsApp keeps them once they've downloaded).");

  if (args.list === true) {
    return text(`${notes.length} newest of ${listed.result.total}:\n` + notes.map(describe).join("\n"));
  }

  const wanted = typeof args.id === "string" ? [args.id] : notes.slice(0, MAX_TRANSCRIBE).map((n) => n.id);
  const out: string[] = [];
  for (const id of wanted) {
    const got = await call(h, { action: "get", id });
    if ("error" in got) { out.push(`${id}: ${got.error}`); continue; }
    const meta = notes.find((n) => n.id === id) ?? { id, app: got.result.app, at: got.result.at, bytes: 0 };
    const audio = Uint8Array.from(atob(String(got.result.audio_base64 ?? "")), (c) => c.charCodeAt(0));
    let words: string;
    try {
      words = (await transcribe(env, audio, String(got.result.mime ?? "audio/ogg"), args.language)).trim();
    } catch (e) {
      words = `(couldn't transcribe: ${e instanceof Error ? e.message : String(e)})`;
    }
    out.push(`${describe(meta)}\n"${words || "(no speech heard)"}"`);
  }
  return text(out.join("\n\n"));
}

/**
 * "What is this video saying?": the phone records what it's playing (or its mic)
 * for a few seconds; the words come back. Same transcriber as voice notes.
 */
export async function listenTool(env: Env, h: ReturnType<typeof hub>, args: Record<string, any>): Promise<ToolResult> {
  if (!env.AI) return err("Listening needs Workers AI, which isn't enabled on this server.");
  const most = Math.min(60, Math.max(2, Number(args.seconds) || 30));
  // Up to the longest it may listen, plus time for the user to tap Start (playback only).
  const got = await call(h, { seconds: most, fixed: args.fixed === true, source: args.source === "playback" ? "playback" : "mic" }, "listen", most * 1000 + 50_000);
  if ("error" in got) return err(got.error);
  const r = got.result;
  const seconds = Number(r.seconds) || most;
  if (Number(r.peak) < 0.002) {
    return text(r.source === "playback"
      ? `Heard silence for ${seconds}s. Nothing was playing, or that app blocks recording its sound; try again without source "playback".`
      : `Heard silence for ${seconds}s. Is the sound on? With headphones in, try source "playback".`);
  }
  const audio = Uint8Array.from(atob(String(r.audio_base64 ?? "")), (c) => c.charCodeAt(0));
  try {
    const words = (await transcribe(env, audio, "audio/wav", args.language)).trim();
    return text(`${r.source === "mic" ? "Microphone" : "Phone audio"}, ${seconds}s:\n"${words || "(no speech, maybe only music)"}"`);
  } catch (e) {
    return err(`Couldn't transcribe: ${e instanceof Error ? e.message : String(e)}`);
  }
}

/**
 * Audio in, words out.
 *
 * Two speech-to-text models are available on Workers AI:
 *   nova(env, audio, mime, language?)  Deepgram Nova-3: fast, punctuated, reads WhatsApp's
 *                                      Ogg/Opus directly; best in English (language "multi"
 *                                      handles a few others mixed together).
 *   whisper(env, audio, language?)     OpenAI Whisper large-v3-turbo: ~100 languages with
 *                                      auto-detect, a little slower.
 * `language` is whatever the caller passed (e.g. "en", "ur"), or undefined.
 */
async function transcribe(env: Env, audio: Uint8Array, mime: string, language?: string): Promise<string> {
  // A known non-English language goes straight to Whisper (Nova is strongest in English).
  if (language && !language.toLowerCase().startsWith("en")) return whisper(env, audio, language);
  // Otherwise Nova first (fastest); Whisper catches what it misses: an error, or
  // nothing heard because the speech was another language or under music.
  try {
    const words = (await nova(env, audio, mime, language)).trim();
    if (words) return words;
  } catch (e) {
    console.error("nova", String(e));
  }
  return heardSpeech(await whisper(env, audio, language));
}

/**
 * Whisper, given music with no clear words, tends to invent one line and repeat
 * it ("I'm gonna talk to you. I'm gonna talk to you."). A transcript that is the
 * same short sentence over and over is treated as no speech.
 */
function heardSpeech(text: string): string {
  const parts = text.split(/(?<=[.!?])\s+/).map((s) => s.trim().toLowerCase()).filter(Boolean);
  if (parts.length >= 2 && new Set(parts).size === 1) return "";
  return text;
}

async function nova(env: Env, audio: Uint8Array, mime: string, language?: string): Promise<string> {
  const res = (await env.AI!.run("@cf/deepgram/nova-3", {
    audio: { body: new Blob([audio]).stream(), contentType: mime },
    smart_format: true,
    punctuate: true,
    ...(language ? { language } : { detect_language: true }),
  })) as Ai_Cf_Deepgram_Nova_3_Output;
  return res.results?.channels?.[0]?.alternatives?.[0]?.transcript ?? "";
}

async function whisper(env: Env, audio: Uint8Array, language?: string): Promise<string> {
  let bin = "";
  for (let i = 0; i < audio.length; i += 0x8000) bin += String.fromCharCode(...audio.subarray(i, i + 0x8000));
  const res = (await env.AI!.run("@cf/openai/whisper-large-v3-turbo", {
    audio: btoa(bin),
    ...(language ? { language } : {}),
    vad_filter: true,
  })) as Ai_Cf_Openai_Whisper_Large_V3_Turbo_Output;
  return res.text ?? "";
}

/** "PTT-20261210-WA0004.opus · WhatsApp · received 12 min ago · 0:14" */
function describe(n: Note): string {
  const len = n.seconds != null ? ` · ${Math.floor(n.seconds / 60)}:${String(n.seconds % 60).padStart(2, "0")}` : "";
  return `${n.id} · ${n.app} · ${n.sent ? "sent" : "received"} ${ago(n.at)}${len}`;
}

function ago(at: number): string {
  const m = Math.round((Date.now() - at) / 60_000);
  if (m < 1) return "just now";
  if (m < 60) return `${m} min ago`;
  if (m < 48 * 60) return `${Math.round(m / 60)} h ago`;
  return `${Math.round(m / 1440)} days ago`;
}

async function call(h: ReturnType<typeof hub>, args: Record<string, unknown>, tool = "voice_notes", waitMs = 50_000): Promise<{ result: Record<string, any> } | { error: string }> {
  const o: RunOutcome = await h.run(tool, args as Record<string, any>, waitMs);
  if (o.kind === "offline") return { error: `PHONE_OFFLINE: ${o.message} Ask the user to open Pasiphae on the phone.` };
  if (o.kind === "running") return { error: "The phone is busy; try again in a moment." };
  if (!o.body.ok) return { error: `${o.body.error?.code ?? "ERROR"}: ${o.body.error?.message ?? ""}` };
  return { result: o.body.result ?? {} };
}

const text = (t: string): ToolResult => ({ content: [{ type: "text", text: t }] });
const err = (t: string): ToolResult => ({ content: [{ type: "text", text: t }], isError: true });
