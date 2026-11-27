// What Pasiphae writes for itself after a run, with the small model: one note on
// how an app works (a route that worked, or a lesson from a run that didn't), and
// a running summary of the conversation that has scrolled out of view.

import Anthropic from "@anthropic-ai/sdk";
import { bearer, userFromToken } from "./accounts";
import { hub, type Env } from "./env";
import { FAST_MODEL } from "./route";


type Hub = ReturnType<typeof hub>;
type Turn = { role: "user" | "assistant"; text: string };

/** One short answer from the small model. "" when it declines or fails: these notes are never worth an error. */
async function quick(env: Env, system: string, user: string, maxTokens: number): Promise<string> {
  try {
    const client = new Anthropic({ apiKey: env.ANTHROPIC_API_KEY });
    const message = await client.messages.create({
      model: env.ASSISTANT_FAST_MODEL || FAST_MODEL,
      max_tokens: maxTokens,
      system,
      messages: [{ role: "user", content: user }],
      thinking: { type: "disabled" },
      output_config: { effort: "low" },
    } as unknown as Anthropic.MessageCreateParamsNonStreaming);
    if (message.stop_reason === "refusal") return "";
    return message.content
      .filter((b): b is Anthropic.TextBlock => b.type === "text")
      .map((b) => b.text)
      .join("\n")
      .trim();
  } catch (e) {
    console.error("note skipped:", e instanceof Anthropic.APIError ? `${e.status} ${e.message}` : String(e));
    return "";
  }
}

const LEARN = `You keep a phone assistant's notebook of how apps work. From one finished job, write at most one note that would make the same kind of job faster or safer next time.
Only how the app's screens work: where things are, the order of taps, what a button is called, what to wait for.
Never include people's names, message text, phone numbers, addresses or anything else personal.
Under 25 words, plain words.
If the job worked: start with "To <do this kind of thing>:" and give the route as short steps joined by " → ".
If it failed or was stopped: say what to do differently next time.
If nothing reusable was learned, or a note already listed covers it, answer NONE.
Answer in exactly two lines:
APP: <the app's everyday name, like WhatsApp>
NOTE: <the note>`;

export interface RunRecord {
  asked: string;
  /** One line per action taken: what was tried, and how it failed if it did. */
  trail: string[];
  outcome: "done" | "failed" | "stopped";
  reply: string;
}

/**
 * Is there anything to learn? A job done in one go already knew the way; one that
 * took several goes found a route worth keeping. Any failed or stopped job that
 * touched an app may hold a lesson.
 */
export function worthLearning(run: RunRecord): boolean {
  const acts = run.trail.filter((t) => /^(phone|pc)_act\b/.test(t)).length;
  return run.outcome === "done" ? acts >= 2 : acts >= 1;
}

/** After a run: maybe one new skill note. Returns what was saved, if anything. */
export async function learnFromRun(env: Env, h: Hub, run: RunRecord): Promise<{ app: string; note: string } | null> {
  if (!worthLearning(run)) return null;
  const known = await h.skills();
  const answer = await quick(
    env,
    LEARN,
    [
      `They asked: ${run.asked.slice(0, 300)}`,
      `What was done, in order:\n${run.trail.slice(-30).join("\n")}`,
      `How it ended: ${run.outcome === "done" ? "worked" : run.outcome === "stopped" ? "they stopped it" : "failed"}${run.reply ? ` ("${run.reply.slice(0, 160)}")` : ""}`,
      known.length ? `Notes already kept:\n${known.map((s) => `${s.app}: ${s.note}`).join("\n")}` : "",
    ]
      .filter(Boolean)
      .join("\n\n"),
    200,
  );
  const app = answer.match(/^APP:\s*(.+)$/im)?.[1]?.trim() ?? "";
  const note = answer.match(/^NOTE:\s*(.+)$/im)?.[1]?.trim() ?? "";
  if (!app || !note || /^none\b/i.test(app) || /^none\b/i.test(note)) return null;
  const added = await h.addSkill(app, note, run.outcome === "done" ? "route" : "lesson");
  return added ? { app, note } : null;
}

const SUMMARIZE = `You keep the running summary of a conversation between a person and their phone assistant. Fold the new turns into the summary so far.
Keep what later requests may refer to: what they asked for, what was done and where (apps, names of businesses or people they mentioned), what is unfinished, decisions they made.
Drop pleasantries and step-by-step detail. Plain sentences, under 180 words. Answer with the new summary only.`;

/** Turns that scrolled out of the kept conversation live on, briefly, in the summary. */
export async function foldSummary(env: Env, h: Hub, dropped: Turn[]): Promise<void> {
  if (!dropped.length) return;
  const before = await h.chatSummary();
  const next = await quick(
    env,
    SUMMARIZE,
    `Summary so far:\n${before || "(nothing yet)"}\n\nNew turns:\n${dropped.map((t) => `${t.role === "user" ? "Them" : "Assistant"}: ${t.text.slice(0, 600)}`).join("\n")}`,
    400,
  );
  if (next) await h.setChatSummary(next);
}

/** Skills as the assistant reads them: grouped by app, newest last. */
export function skillsForPrompt(skills: { app: string; note: string; kind: string }[]): string {
  const byApp = new Map<string, string[]>();
  for (const s of skills) {
    const key = [...byApp.keys()].find((k) => k.toLowerCase() === s.app.toLowerCase()) ?? s.app;
    byApp.set(key, [...(byApp.get(key) ?? []), s.kind === "lesson" ? `Careful: ${s.note}` : s.note]);
  }
  return [...byApp].map(([app, notes]) => `${app}:\n${notes.map((n) => `- ${n}`).join("\n")}`).join("\n");
}

/** "3 days ago", for a past job. */
export function ago(at: number, now = Date.now()): string {
  const mins = Math.max(0, Math.round((now - at) / 60_000));
  if (mins < 60) return mins <= 1 ? "just now" : `${mins} minutes ago`;
  const hours = Math.round(mins / 60);
  if (hours < 24) return hours === 1 ? "an hour ago" : `${hours} hours ago`;
  const days = Math.round(hours / 24);
  return days === 1 ? "yesterday" : `${days} days ago`;
}

// ── What I learned: the app's screen for reading and editing all of the above. ──

const reply = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json", "Cache-Control": "no-store" } });

/** GET /learned: skills, the profile and the conversation summary. */
export async function handleLearned(request: Request, env: Env): Promise<Response> {
  const user = await userFromToken(env, bearer(request));
  if (!user) return reply({ error: "Sign in again." }, 401);
  const { profile, skills, summary } = await hub(env, user.id).brief();
  return reply({ skills, profile, summary });
}

/** POST /learned {kind: "skill"|"profile", op: "add"|"edit"|"remove", index?, app?, note?}. */
export async function handleLearnedChange(request: Request, env: Env): Promise<Response> {
  const user = await userFromToken(env, bearer(request));
  if (!user) return reply({ error: "Sign in again." }, 401);
  let b: { kind?: string; op?: string; index?: number; app?: string; note?: string };
  try {
    b = await request.json();
  } catch {
    return reply({ error: "Send JSON." }, 400);
  }
  const h = hub(env, user.id);
  const index = Number(b.index);
  const note = String(b.note ?? "");
  let ok = false;
  try {
    if (b.kind === "skill") {
      if (b.op === "add") ok = await h.addSkill(String(b.app ?? ""), note, "route");
      else if (b.op === "edit") ok = await h.editSkill(index, note);
      else if (b.op === "remove") ok = await h.removeSkill(index);
    } else if (b.kind === "profile") {
      if (b.op === "add") ok = (await h.addProfile(note)) > 0;
      else if (b.op === "edit") ok = await h.editProfile(index, note);
      else if (b.op === "remove") ok = (await h.removeProfile(index)) !== null;
    }
  } catch (e) {
    return reply({ error: e instanceof Error ? e.message : String(e) }, 400);
  }
  return ok ? reply({ ok: true }) : reply({ error: "Nothing changed." }, 400);
}
