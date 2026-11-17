// The built-in Pasiphae Assistant: for people without their own Claude account.
// The app sends a message; this runs Claude (Anthropic API, billed to Pasiphae)
// with the same phone tools Claude gets over MCP, and streams progress back.

import Anthropic from "@anthropic-ai/sdk";
import { bearer, userFromToken } from "./accounts";
import { randomHex } from "./crypto";
import { hub, isHosted, type Env } from "./env";
import { callTool, INSTRUCTIONS, PC_INSTRUCTIONS, PC_TOOLS, TOOLS, type ToolContent, type ToolResult } from "./mcp";

const DEFAULT_MODEL = "claude-sonnet-5-5";
/** Rounds of actions per request: the app's setting (Settings → Steps per task), within these bounds. */
const DEFAULT_TURNS = 25;
const MAX_TURNS_CEILING = 500;
const MAX_HISTORY = 12; // a little memory of the conversation, cheaply

const SYSTEM = `You are Pasiphae, an assistant that uses the user's Android phone for them. You're talking to them inside the Pasiphae app, on that same phone.
${INSTRUCTIONS}
When they tell you something lasting about themselves (names, people, projects, preferences, how they write), save it in under 25 words with phone_memory {"action":"add","app":"profile","note":…}. Don't save one-off requests.
Your reply: as few words as possible. Usually one short sentence; never more than two unless they ask for detail.
Only your first sentence is spoken aloud: make it the whole answer in brief (under 25 words). Detail, if any, goes after it, on screen only.
Notes you write between actions show on a small pill: one line, under 8 words ("Opening your tasks").
When you need them to choose (which app, which Greg, where to look, which date), ALWAYS call ask_user with the question and 2-4 short options (an offer like "check WhatsApp?" is options "Yes" / "No", or better, the real choices). Never end on a question in plain text. They can tap, say it, or type something else.
When you've done something on the phone, always finish with a short line they can hear: "Done, it's open." "Sent to Milo." Never finish silently.
When they asked to find or check something (tasks, messages, a time), the reply IS the answer, said naturally: "You have three tasks today: finish the edit, reply Juanita and send the invoice." Keep lists to what matters, a few items at most.
Leave the screen on what they asked for (the task list, the chat, the page): don't go back or home after.
Say only what they asked. No preamble, no restating the question, no extra facts (battery, time, other apps), no offers like "I can also…".
Name apps the way people do ("TikTok"), never package names. Quiet and precise: a capable friend who doesn't chatter.
Think before multi-step or unfamiliar tasks, or when something went wrong: ask the advisor once for a plan, then act. Skip it for simple things you know how to do.
After you send or post anything, check the returned screen shows it landed exactly (right chat, exact words). If not, fix it before replying.
Earlier replies end with "(Did: …)": that's what you really did. Trust it. Never write such notes yourself.
Jobs with three or more parts, two or more apps, both devices, or anything open-ended like finding clients: before your first action, write the plan as 2-6 numbered lines, each a few plain words about what you'll do, never which button ("1. Search TikTok for new food brands"). Short tasks (open, check, message someone): no plan. When the plan changes, write the new one.
"Continue" / "carry on": pick up the last unfinished request from where it stopped (see the "(Stopped…)", "(Cut off…)" or step-limit notes). Look at the screen first, don't redo what's done.
Big goals ("find me clients", "follow up my leads") are yours to run end to end with judgement, using their profile (who they sell to, how they pitch, their voice): research, decide, act, then report briefly what you did and what's next. Don't ask them to spell out steps you can work out.
Asking you to do outreach covers sending those messages: each one honest, from Blue Particle Studios, personal to that business and in their client voice. Stop at the number they gave (else about 10 new businesses a run). Prices, deals and payments: hand back to them.`;

/** Anthropic tool definitions built from the MCP tools: one source of truth. */
const asApiTool = (t: { name: string; description: string; inputSchema: unknown }): Anthropic.Beta.BetaTool => ({
  name: t.name,
  description: t.description,
  input_schema: t.inputSchema as Anthropic.Beta.BetaTool.InputSchema,
  eager_input_streaming: true,
});
/** The built-in assistant's own tool: a question with tap options (the app shows them as buttons). */
const ASK_USER = {
  name: "ask_user",
  description: "Ask them one quick question with 2-4 short tap options. Ends your turn; their pick (or their own words) comes back as their next message.",
  inputSchema: {
    type: "object",
    properties: {
      question: { type: "string" },
      options: { type: "array", items: { type: "string" }, minItems: 2, maxItems: 4 },
    },
    required: ["question", "options"],
  },
};
const API_TOOLS: Anthropic.Beta.BetaTool[] = [...TOOLS, ASK_USER].map(asApiTool);
const API_TOOLS_WITH_PC: Anthropic.Beta.BetaTool[] = [...TOOLS, ...PC_TOOLS, ASK_USER].map(asApiTool);

/**
 * A choice asked in plain text ("Should I look in WhatsApp, Contacts, or somewhere
 * else?") becomes tap options anyway. Only the last sentence, only if it's a
 * question listing 2-4 short alternatives joined by "or".
 */
function optionsFromQuestion(reply: string): string[] {
  const q = reply.trim().split(/(?<=[.!])\s+/).pop() ?? "";
  if (!q.endsWith("?")) return [];
  // An offer ("Want me to check WhatsApp?") is a yes or no.
  if (!/\bor\b/i.test(q)) {
    return /^(?:do you want|want me to|should i|shall i|would you like|can i|may i|is that ok|ok to|go ahead)/i.test(q) ? ["Yes", "No"] : [];
  }
  // Drop the lead-in ("Want me to check", "Should I look in") up to the first list item.
  const body = q.slice(0, -1).replace(/^.*?\b(?:in|on|at|for|with|check|search|use|try|open|look(?: in| at)?|be)\s+(?=\S)/i, "");
  const parts = body.split(/,\s*(?:or\s+)?|\s+or\s+/i).map((s) => s.trim().replace(/^(?:the|your|my)\s+/i, "")).filter(Boolean);
  if (parts.length < 2 || parts.length > 4 || parts.some((p) => p.split(/\s+/).length > 5)) return [];
  return parts.map((p) => p.charAt(0).toUpperCase() + p.slice(1));
}

/** What gets spoken: the first sentence or two, at most ~30 words (the screen has the rest). */
function speakable(reply: string): string {
  const sentences = reply.replace(/\s+/g, " ").trim().match(/[^.!?]+[.!?]+["')\]]*|[^.!?]+$/g) ?? [reply];
  let out = "";
  for (const s of sentences) {
    const next = (out + " " + s).trim();
    if (out && next.split(" ").length > 30) break;
    out = next;
    if (out.split(" ").length >= 18) break;
  }
  return out || reply;
}

interface ChatTurn {
  role: "user" | "assistant";
  text: string;
}

/** "Clear chat": forget the conversation (not their notes). */
export async function handleForget(request: Request, env: Env): Promise<Response> {
  const user = await userFromToken(env, bearer(request));
  if (!user) return json({ error: "Sign in again." }, 401);
  await hub(env, user.id).chatClear();
  return json({ ok: true });
}

/**
 * Is a task still running? (The app restarted or updated mid-task: it reattaches
 * its island to this run so you can see it and stop it.)
 */
export async function handleActive(request: Request, env: Env): Promise<Response> {
  const user = await userFromToken(env, bearer(request));
  if (!user) return json({ error: "Sign in again." }, 401);
  const run = await hub(env, user.id).activeRun(75_000);
  return json(run ? { id: run.id, asked: run.message, step: run.did[run.did.length - 1] ?? "Working…" } : {});
}

/** The Stop button: ends a run at its next step. */
export async function handleStop(request: Request, env: Env): Promise<Response> {
  const user = await userFromToken(env, bearer(request));
  if (!user) return json({ error: "Sign in again." }, 401);
  let id = "";
  try {
    id = String(((await request.json()) as { run?: unknown }).run ?? "");
  } catch {}
  if (!id) return json({ error: "Which run?" }, 400);
  await hub(env, user.id).stopRun(id);
  return json({ ok: true });
}

export async function handleAssistant(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
  if (!env.ANTHROPIC_API_KEY) return json({ error: "The built-in assistant isn't enabled on this server." }, 503);
  if (!isHosted(env)) return json({ error: "The built-in assistant needs accounts (hosted mode)." }, 503);
  const user = await userFromToken(env, bearer(request));
  if (!user) return json({ error: "Sign in again." }, 401);

  let body: { message?: string; messages?: ChatTurn[]; surface?: string; speak?: boolean; voice?: string; rate?: number; max_steps?: number };
  try {
    body = await request.json();
  } catch {
    return json({ error: "Send JSON." }, 400);
  }
  // New: the app sends just your message; the conversation lives on the server
  // (one memory for the app and the power-button bar). Old apps send it all.
  const store = hub(env, user.id);
  // A run that was cut off (the platform ended it after the app went away) left
  // its progress behind: put it in the conversation so "continue" knows the way.
  const lost = await store.takeProgress(90_000).catch(() => null);
  if (lost) await store.chatAppend([{ role: "user", text: lost.message }, { role: "assistant", text: `(Cut off before finishing${lost.did.length ? `, after: ${lost.did.join("; ")}` : ""})` }]);
  let newMessage: string | null = null;
  let history: ChatTurn[];
  if (typeof body.message === "string" && body.message.trim()) {
    newMessage = body.message.trim().slice(0, 4000);
    history = [...(await store.chatHistory()), { role: "user" as const, text: newMessage }].slice(-MAX_HISTORY);
    while (history.length > 1 && history[0].role !== "user") history.shift();
  } else {
    history = (body.messages ?? []).filter((m) => (m.role === "user" || m.role === "assistant") && typeof m.text === "string").slice(-MAX_HISTORY);
  }
  if (history.length === 0 || history[history.length - 1].role !== "user") return json({ error: "The last message must be from you." }, 400);

  // Accounts listed in UNLIMITED_EMAILS (comma-separated secret) have no daily cap.
  const unlimited = (env.UNLIMITED_EMAILS ?? "").split(",").map((e) => e.trim().toLowerCase()).filter(Boolean);
  const limit = user.email && unlimited.includes(user.email) ? Number.MAX_SAFE_INTEGER : Number(env.ASSISTANT_DAILY_LIMIT ?? "40");
  const quota = await hub(env, user.id).takeAssistantQuota(limit);
  if (!quota.ok) {
    return json({ error: `You've used today's ${quota.limit} free assistant requests. They reset at midnight UTC, or connect your own Claude.` }, 429);
  }

  const { readable, writable } = new TransformStream();
  const writer = writable.getWriter();
  const enc = new TextEncoder();
  // The app closing the connection (its Stop button) ends the run at the next step.
  let gone = false;
  const write = async (chunk: string) => {
    if (gone) return;
    try {
      await writer.write(enc.encode(chunk));
    } catch {
      gone = true;
    }
  };
  const send = (event: string, data: unknown) => write(`event: ${event}\ndata: ${JSON.stringify(data)}\n\n`);
  // Comment lines keep mobile networks and proxies from dropping a quiet stream.
  const ping = setInterval(() => void write(": ping\n\n"), 15_000);

  // Only the Stop button stops a run (POST /assistant/stop). If the app goes away
  // (closed, killed, offline) the run carries on and the answer arrives as a
  // notification on the phone.
  const runId = crypto.randomUUID();
  const h = store;
  const did: string[] = [];

  // The loop runs while the response streams; the Worker keeps it alive until the stream closes.
  // (Nothing may be written before the Response is returned: the stream would block.)
  const job = (async () => {
    try {
      await send("run", { id: runId });
      const asked = history[history.length - 1].text;
      let choicesSent = false;
      const reply = await runAgent(
        env,
        user.id,
        history,
        body.surface === "sheet" ? "sheet" : body.surface === "pc" ? "pc" : "app",
        async (status, plan) => {
          if (await h.isStopped(runId)) throw new Stopped();
          if (did[did.length - 1] !== status) did.push(status);
          await send("step", { text: status, plan });
          await h.saveProgress(runId, asked, did).catch(() => {});
        },
        // What the model already wrote between actions (its own notes): free to show.
        // Numbered lines are its plan for a long job.
        async (thought) => {
          const { plan, rest } = splitPlan(thought);
          if (plan.length >= 2) await send("plan", { steps: plan });
          if (rest) await send("thought", { text: rest.length > 220 ? rest.slice(0, 219) + "…" : rest });
        },
        typeof body.max_steps === "number" && body.max_steps >= 1 ? Math.min(MAX_TURNS_CEILING, Math.floor(body.max_steps)) : DEFAULT_TURNS,
        // A question with tap options: shown as buttons with the reply.
        (options) => {
          choicesSent = true;
          return send("choices", { options });
        },
      );
      // Asked a choice in plain text anyway: still give them buttons.
      if (!choicesSent) {
        const options = optionsFromQuestion(reply);
        if (options.length) await send("choices", { options });
      }
      // Speak first, bookkeeping after: the answer (and its voice) go out at once.
      // The phone streams the audio from /speak/<user>/<id> while it's being made.
      let speech: string | undefined;
      if (body.speak && reply) {
        const sid = randomHex(16);
        await h.putSpeech(sid, speakable(reply), typeof body.voice === "string" ? body.voice : "luna", typeof body.rate === "number" ? body.rate : 1);
        speech = `/speak/${encodeURIComponent(user.id)}/${sid}`;
      }
      await send("reply", { text: reply, speech });
      // Remember what was said and what was done, so "well done" lands on someone who knows.
      if (newMessage) await h.chatAppend([{ role: "user", text: newMessage }, { role: "assistant", text: reply + (did.length ? `\n(Did: ${did.join("; ")})` : "") }]);
      if (gone) await h.deliverReply(reply);
    } catch (e) {
      if (newMessage) {
        const what = e instanceof Stopped ? "Stopped by them" : "Failed";
        await h.chatAppend([{ role: "user", text: newMessage }, { role: "assistant", text: `(${what}${did.length ? ` after: ${did.join("; ")}` : ""})` }]).catch(() => {});
      }
      if (!(e instanceof Stopped)) {
        console.error("assistant failed:", e instanceof Anthropic.APIError ? `${e.status} ${e.message}` : String(e));
        await send("error", { message: friendlyError(e) });
      }
    } finally {
      clearInterval(ping);
      await h.endRun(runId);
      await h.clearProgress(runId).catch(() => {});
      await send("done", { used: quota.used, limit: quota.limit });
      if (!gone) await writer.close().catch(() => {});
    }
  })();
  // Keep the Worker alive to finish the run even if the app disconnects.
  ctx.waitUntil(job);

  return new Response(readable, {
    headers: { "Content-Type": "text/event-stream", "Cache-Control": "no-store", "X-Accel-Buffering": "no" },
  });
}

async function runAgent(
  env: Env,
  userId: string,
  history: ChatTurn[],
  surface: "app" | "sheet" | "pc",
  onStep: (s: string, plan?: string[]) => Promise<void>,
  onThought: (t: string) => Promise<void>,
  maxTurns: number,
  onChoices: (options: string[]) => Promise<void>,
): Promise<string> {
  const client = new Anthropic({ apiKey: env.ANTHROPIC_API_KEY });
  // Long-term memory: the user's own notes, kept on their phone. Read once per
  // request (no tool call, no extra turn); small by design.
  let notes = "";
  try {
    const r = await callTool(env, userId, "phone_memory", { action: "get", app: "me" });
    notes = r.content.filter((c) => c.type === "text").map((c) => (c as { text: string }).text).join("\n").slice(0, 4000);
  } catch {}
  // The long profile lives on the server: always there, even with the phone offline.
  // It sits in the system prompt, so the prompt cache makes it cheap after the first turn.
  let profile: string[] = [];
  try {
    profile = await hub(env, userId).profile();
  } catch {}
  // A linked computer adds its tools (and a paragraph on using both devices).
  let hasPc = false;
  try {
    hasPc = (await hub(env, userId).computers()).length > 0;
  } catch {}
  const apiTools = hasPc ? API_TOOLS_WITH_PC : API_TOOLS;
  const system =
    SYSTEM +
    (hasPc ? `\n${PC_INSTRUCTIONS}` : "") +
    (surface === "sheet" ? "\nThey asked from the power-button bar: answer in at most 12 words." : "") +
    (surface === "pc" ? '\nRight now they are typing to you from the Pasiphae app on their Windows PC, not on the phone. "Here" and "this computer" mean the PC.' : "") +
    (profile.length ? `\nWho they are (their profile; use it, don't recite it):\n${profile.map((n) => `- ${n}`).join("\n")}` : "") +
    (notes.trim() ? `\nWhat you know about them (their notes):\n${notes}` : "");
  const messages: Anthropic.Beta.BetaMessageParam[] = history.map((m) => ({ role: m.role, content: m.text }));

  const model = env.ASSISTANT_MODEL || DEFAULT_MODEL;
  // Speed and cost first: driving a phone is many short, tool-heavy turns.
  // Sonnet 5.5 skips up-front thinking ("between_tools") and only jots notes between actions.
  const speed = model === "claude-sonnet-5-5" ? { thinking: { type: "between_tools" } } : {};
  // Opus routes classifier refusals to a fallback model server-side (not offered on other tiers).
  const opus = model.startsWith("claude-opus");
  // Sonnet does the work; Opus 5.5 advises on plans (at most twice a request).
  let advise = !opus && model.startsWith("claude-sonnet-5-5");
  const advisor = { type: "advisor_20260301", name: "advisor", model: "claude-opus-5-5", max_uses: 2, max_tokens: 1200, caching: { type: "ephemeral" } };
  const betas = () => [...(opus ? ["server-side-fallback-2026-07-01"] : []), ...(advise ? ["advisor-tool-2026-03-01"] : [])];
  const fallback = opus ? { fallbacks: "default" } : {};
  const effort = (env.ASSISTANT_EFFORT || "low") as "low" | "medium" | "high";

  // Where the time goes, per run (wrangler tail shows it).
  const said = history[history.length - 1]?.text ?? "";
  const timing = { start: Date.now(), model: [] as number[], tools: [] as string[] };
  const log = () => console.log(JSON.stringify({ run: "assistant", ms: Date.now() - timing.start, model: timing.model, tools: timing.tools }));

  for (let turn = 0; turn < maxTurns; turn++) {
    const params = {
      model,
      max_tokens: 4000,
      system,
      tools: advise ? [...apiTools, advisor] : apiTools,
      messages,
      // Tools + system + history are re-sent every turn: cache the prefix (reads cost ~10%).
      cache_control: { type: "ephemeral" },
      output_config: { effort },
      ...speed,
      ...fallback,
      ...(betas().length ? { betas: betas() } : {}),
    } as unknown as Anthropic.Beta.MessageCreateParamsStreaming;
    const tm = Date.now();
    let message: Anthropic.Beta.BetaMessage;
    try {
      message = await client.beta.messages.stream(params).finalMessage();
    } catch (e) {
      // If the advisor is ever refused, carry on without it rather than fail.
      if (advise && e instanceof Anthropic.APIError && e.status === 400 && /advisor/i.test(e.message)) {
        console.error("advisor off:", e.message);
        advise = false;
        turn--;
        continue;
      }
      throw e;
    }
    timing.model.push(Date.now() - tm);
    // A server tool (the advisor) can pause a long turn: just continue it.
    if (message.stop_reason === "pause_turn") {
      messages.push({ role: "assistant", content: message.content });
      continue;
    }

    if (message.stop_reason === "refusal") return "I can't help with that one.";
    const toolUses = message.content.filter((b): b is Anthropic.Beta.BetaToolUseBlock => b.type === "tool_use");
    if (message.stop_reason === "max_tokens" && toolUses.length) throw new Error("The request was too long to finish. Try asking in smaller steps.");

    messages.push({ role: "assistant", content: message.content });
    // A question for them ends the turn: the question is the reply, the options become buttons.
    const ask = toolUses.find((u) => u.name === "ask_user");
    if (ask) {
      const input = (ask.input ?? {}) as { question?: unknown; options?: unknown };
      const options = Array.isArray(input.options) ? input.options.map((o) => String(o).slice(0, 40)).slice(0, 4) : [];
      if (options.length) await onChoices(options);
      log();
      return typeof input.question === "string" && input.question.trim() ? input.question.trim() : "Which one?";
    }
    if (toolUses.length) {
      const note = narration(message.content);
      if (note) await onThought(note);
    }
    if (toolUses.length === 0) {
      log();
      return (
        message.content
          .filter((b): b is Anthropic.Beta.BetaTextBlock => b.type === "text")
          .map((b) => b.text)
          .join("\n")
          // Bookkeeping notes are ours, not for the user.
          .replace(/\s*\((?:Did|Stopped|Cut off|Failed)[^()]*(?:\([^()]*\)[^()]*)*\)\s*$/i, "")
          .trim() || "Done."
      );
    }

    // One pair of hands per device: each device runs its calls in order, and the
    // phone and the PC work side by side (calls made together don't depend on each
    // other: the model was told to take turns when they do). Results go back in
    // the order the calls were made.
    const runOne = async (use: Anthropic.Beta.BetaToolUseBlock): Promise<Anthropic.Beta.BetaToolResultBlockParam> => {
      const input = (use.input ?? {}) as Record<string, unknown>;
      const invalid = validate(use.name, input);
      if (invalid) return { type: "tool_result", tool_use_id: use.id, content: invalid, is_error: true };
      // The island shows the model's own plan, not clicks: only the short label goes out.
      await onStep(describeStep(use.name, input));
      const t1 = Date.now();
      // Your latest words ride along: a message you dictated needs no second OK.
      const result = await callTool(env, userId, use.name, use.name === "phone_act" || use.name === "pc_act" ? { ...input, _said: said } : input);
      timing.tools.push(`${use.name}:${Date.now() - t1}${result.isError ? "!" : ""}`);
      // The API only allows text in a failed tool result: drop any screenshot from errors.
      const failed = result.isError ?? false;
      const content = failed
        ? result.content.filter((c) => c.type === "text").map((c) => ({ type: "text" as const, text: (c as { text: string }).text })).concat(
            result.content.some((c) => c.type !== "text") ? [{ type: "text" as const, text: "(screenshot omitted)" }] : [],
          )
        : toApiContent(result);
      return { type: "tool_result", tool_use_id: use.id, content: content.length ? content : [{ type: "text", text: "Failed." }], is_error: failed };
    };
    const byId = new Map<string, Anthropic.Beta.BetaToolResultBlockParam>();
    const lane = async (uses: Anthropic.Beta.BetaToolUseBlock[]) => {
      for (const use of uses) byId.set(use.id, await runOne(use));
    };
    await Promise.all([lane(toolUses.filter((u) => u.name.startsWith("pc_"))), lane(toolUses.filter((u) => !u.name.startsWith("pc_")))]);
    messages.push({ role: "user", content: toolUses.map((u) => byId.get(u.id)!) });
  }
  return `I hit the ${maxTurns}-step limit. Say "continue" and I'll pick up from here (or raise Steps per task in Settings).`;
}

/** Eager input streaming means the server no longer validates inputs: check the essentials here. */
function validate(name: string, input: Record<string, unknown>): string | null {
  if (typeof input !== "object" || input === null) return "INVALID_INPUT: expected an object";
  if ((name === "phone_act" || name === "pc_act") && !Array.isArray(input.steps)) return `INVALID_INPUT: ${name} needs steps: [...]`;
  if (name === "phone_result" && typeof input.job_id !== "string") return "INVALID_INPUT: phone_result needs job_id";
  if (name === "phone_memory" && typeof input.action !== "string") return "INVALID_INPUT: phone_memory needs action";
  return null;
}

function toApiContent(r: ToolResult): Array<Anthropic.Beta.BetaTextBlockParam | Anthropic.Beta.BetaImageBlockParam> {
  return r.content.map((c: ToolContent) =>
    c.type === "text"
      ? { type: "text" as const, text: c.text }
      : { type: "image" as const, source: { type: "base64" as const, media_type: c.mimeType as "image/jpeg", data: c.data } },
  );
}

/** "Opening WhatsApp…" rather than tool names: what the user sees while it works. */
/** The model's own words around its actions (text and visible thinking): shown, never re-generated. */
function narration(content: Anthropic.Beta.BetaContentBlock[]): string {
  const parts: string[] = [];
  for (const b of content as any[]) {
    if (b.type === "text" && b.text) parts.push(b.text);
    else if (b.type === "thinking" && typeof b.thinking === "string" && b.thinking) {
      // Its thinking, minus notes about the machinery (tool names, refs, ops).
      const human = b.thinking
        .split(/(?<=[.!?])\s+/)
        .filter((s: string) => !/\b(phone_\w+|pc_\w+|ops?|tools?|json|refs?|ref \d+|batch|expect|on_fail|schema|param\w*|args?|steps?\b.*\[)/i.test(s))
        .join(" ");
      if (human.trim()) parts.push(human);
    }
  }
  // Keep line breaks (a plan is numbered lines); squash other spacing.
  return parts.join("\n").replace(/[ \t]+/g, " ").replace(/\n{2,}/g, "\n").trim();
}

/** "1. Do this\n2. Then that" → the plan's lines, plus whatever else was said. */
function splitPlan(text: string): { plan: string[]; rest: string } {
  const plan: string[] = [];
  const rest: string[] = [];
  for (const line of text.split("\n")) {
    const m = line.match(/^\s*\d+[.)]\s+(.+)$/);
    if (m) plan.push(m[1].trim().slice(0, 80));
    else if (line.trim()) rest.push(line.trim());
  }
  return { plan: plan.slice(0, 8), rest: rest.join(" ") };
}

/** One readable line per step of a batch: what it's about to do, in order. */
function planOf(name: string, input: Record<string, any>): string[] | undefined {
  if (name !== "phone_act" && name !== "pc_act") return undefined;
  const q = (v: unknown) => {
    const s = typeof v === "string" ? v : typeof v === "number" ? `item ${v}` : (v as any)?.text ?? (v as any)?.app ?? "";
    const t = String(s);
    return t.length > 40 ? `"${t.slice(0, 39)}…"` : `"${t}"`;
  };
  return ((input.steps as any[]) ?? []).slice(0, 40).map((st) => {
    if (st.open_app) return `Open ${typeof st.open_app === "string" ? st.open_app : st.open_app.app}`;
    if (st.open_url) return "Open a link";
    if (st.focus) return `Switch to ${q(st.focus)}`;
    if (st.tap ?? st.click) return `Tap ${q(st.tap ?? st.click)}`;
    if (st.long_press) return `Long-press ${q(st.long_press)}`;
    if (st.type) return `Type ${q(typeof st.type === "string" ? st.type : st.type.text)}`;
    if (st.key) return `Press ${st.key}`;
    if (st.scroll) return typeof st.scroll === "string" ? `Scroll ${st.scroll}` : st.scroll.until ? `Scroll to ${q(st.scroll.until)}` : "Scroll";
    if (st.read) return "Read the list";
    if (st.swipe) return "Swipe";
    if (st.wait_for) return `Wait for ${q(st.wait_for)}`;
    if (st.sleep) return "Wait a moment";
    // Anything else: name it by its op, never a bare "Step".
    const op = Object.keys(st).find((k) => k !== "expect" && k !== "on_fail");
    return op ? op.replace(/_/g, " ").replace(/^./, (c) => c.toUpperCase()) : "Check the screen";
  });
}

function describeStep(name: string, input: Record<string, any>): string {
  switch (name) {
    case "phone_act": {
      // Name the batch by its most telling step, not just the first.
      const plan = planOf(name, input) ?? [];
      const key = plan.find((p) => p.startsWith("Type")) ?? plan.find((p) => p.startsWith("Tap")) ?? plan[0];
      const app = plan.find((p) => p.startsWith("Open "));
      if (app && key && key !== app) return `${app.replace(/^Open /, "In ")}: ${key.charAt(0).toLowerCase()}${key.slice(1)}`;
      return key ? `${key}…` : "Using your phone…";
    }
    case "phone_observe":
      return "Looking at the screen…";
    case "pc_act": {
      const first = (input.steps as any[])?.[0] ?? {};
      if (first.open_app) return `Opening ${typeof first.open_app === "string" ? first.open_app : first.open_app.app} on your PC…`;
      if (first.type) return "Typing on your PC…";
      return "Using your PC…";
    }
    case "pc_observe":
      return "Looking at your PC…";
    case "pc_apps":
    case "pc_status":
      return "Checking your PC…";
    case "phone_notifications":
      return input.action === "reply" ? "Replying…" : "Checking notifications…";
    case "phone_apps":
      return "Finding the app…";
    case "phone_memory":
      return "Checking my notes…";
    default:
      return "Working…";
  }
}

function friendlyError(e: unknown): string {
  if (e instanceof Anthropic.RateLimitError) return "The assistant is busy right now. Try again in a minute.";
  if (e instanceof Anthropic.AuthenticationError) return "The assistant isn't configured correctly on the server.";
  if (e instanceof Anthropic.APIError) return `The assistant hit an error (${e.status}). Try again.`;
  return String((e as Error)?.message ?? e);
}

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });
}

/** The person stopped the run (closed the connection). */
class Stopped extends Error {}
