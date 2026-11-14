// The built-in Pasiphae Assistant: for people without their own Claude account.
// The app sends a message; this runs Claude (Anthropic API, billed to Pasiphae)
// with the same phone tools Claude gets over MCP, and streams progress back.

import Anthropic from "@anthropic-ai/sdk";
import { bearer, userFromToken } from "./accounts";
import { randomHex } from "./crypto";
import { hub, isHosted, type Env } from "./env";
import { callTool, INSTRUCTIONS, TOOLS, type ToolContent, type ToolResult } from "./mcp";

const DEFAULT_MODEL = "claude-sonnet-5-5";
const MAX_TURNS = 16;
const MAX_HISTORY = 12; // a little memory of the conversation, cheaply

const SYSTEM = `You are Pasiphae, an assistant that uses the user's Android phone for them. You're talking to them inside the Pasiphae app, on that same phone.
${INSTRUCTIONS}
When they tell you something lasting about themselves (names, preferences, how they write), save it in under 12 words with phone_memory {"action":"add","app":"me","note":…}. Don't save one-off requests.
Your reply: as few words as possible. Usually one short sentence; never more than two unless they ask for detail.
Say only what they asked. No preamble, no restating the question, no extra facts (battery, time, other apps), no offers like "I can also…".
Name apps the way people do ("TikTok"), never package names. Quiet and precise: a capable friend who doesn't chatter.
Think before multi-step or unfamiliar tasks, or when something went wrong: ask the advisor once for a plan, then act. Skip it for simple things you know how to do.
After you send or post anything, check the returned screen shows it landed exactly (right chat, exact words). If not, fix it before replying.
Earlier replies end with "(Did: …)": that's what you really did. Trust it.`;

/** Anthropic tool definitions built from the MCP tools: one source of truth. */
const API_TOOLS: Anthropic.Beta.BetaTool[] = TOOLS.map((t) => ({
  name: t.name,
  description: t.description,
  input_schema: t.inputSchema as Anthropic.Beta.BetaTool.InputSchema,
  eager_input_streaming: true,
}));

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

  let body: { message?: string; messages?: ChatTurn[]; surface?: string; speak?: boolean; voice?: string };
  try {
    body = await request.json();
  } catch {
    return json({ error: "Send JSON." }, 400);
  }
  // New: the app sends just your message; the conversation lives on the server
  // (one memory for the app and the power-button bar). Old apps send it all.
  const store = hub(env, user.id);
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

  const quota = await hub(env, user.id).takeAssistantQuota(Number(env.ASSISTANT_DAILY_LIMIT ?? "40"));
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
      const reply = await runAgent(env, user.id, history, body.surface === "sheet", async (status) => {
        if (await h.isStopped(runId)) throw new Stopped();
        if (did[did.length - 1] !== status) did.push(status);
        await send("step", { text: status });
      });
      // Speak first, bookkeeping after: the answer (and its voice) go out at once.
      // The phone streams the audio from /speak/<user>/<id> while it's being made.
      let speech: string | undefined;
      if (body.speak && reply) {
        const sid = randomHex(16);
        await h.putSpeech(sid, reply, typeof body.voice === "string" ? body.voice : "luna");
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

async function runAgent(env: Env, userId: string, history: ChatTurn[], sheet: boolean, onStep: (s: string) => Promise<void>): Promise<string> {
  const client = new Anthropic({ apiKey: env.ANTHROPIC_API_KEY });
  // Long-term memory: the user's own notes, kept on their phone. Read once per
  // request (no tool call, no extra turn); small by design.
  let notes = "";
  try {
    const r = await callTool(env, userId, "phone_memory", { action: "get", app: "me" });
    notes = r.content.filter((c) => c.type === "text").map((c) => (c as { text: string }).text).join("\n").slice(0, 1200);
  } catch {}
  const system =
    SYSTEM +
    (sheet ? "\nThey asked from the power-button bar: answer in at most 12 words." : "") +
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

  for (let turn = 0; turn < MAX_TURNS; turn++) {
    const params = {
      model,
      max_tokens: 4000,
      system,
      tools: advise ? [...API_TOOLS, advisor] : API_TOOLS,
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
    if (toolUses.length === 0) {
      log();
      return message.content
        .filter((b): b is Anthropic.Beta.BetaTextBlock => b.type === "text")
        .map((b) => b.text)
        .join("\n")
        .trim() || "Done.";
    }

    // One pair of hands: run the phone tools in order, return all results together.
    const results: Anthropic.Beta.BetaToolResultBlockParam[] = [];
    for (const use of toolUses) {
      const input = (use.input ?? {}) as Record<string, unknown>;
      const invalid = validate(use.name, input);
      if (invalid) {
        results.push({ type: "tool_result", tool_use_id: use.id, content: invalid, is_error: true });
        continue;
      }
      await onStep(describeStep(use.name, input));
      const t1 = Date.now();
      // Your latest words ride along: a message you dictated needs no second OK.
      const result = await callTool(env, userId, use.name, use.name === "phone_act" ? { ...input, _said: said } : input);
      timing.tools.push(`${use.name}:${Date.now() - t1}${result.isError ? "!" : ""}`);
      // The API only allows text in a failed tool result: drop any screenshot from errors.
      const failed = result.isError ?? false;
      const content = failed
        ? result.content.filter((c) => c.type === "text").map((c) => ({ type: "text" as const, text: (c as { text: string }).text })).concat(
            result.content.some((c) => c.type !== "text") ? [{ type: "text" as const, text: "(screenshot omitted)" }] : [],
          )
        : toApiContent(result);
      results.push({ type: "tool_result", tool_use_id: use.id, content: content.length ? content : [{ type: "text", text: "Failed." }], is_error: failed });
    }
    messages.push({ role: "user", content: results });
  }
  return "That took more steps than I'm allowed in one go. Tell me to continue and I'll pick up from here.";
}

/** Eager input streaming means the server no longer validates inputs: check the essentials here. */
function validate(name: string, input: Record<string, unknown>): string | null {
  if (typeof input !== "object" || input === null) return "INVALID_INPUT: expected an object";
  if (name === "phone_act" && !Array.isArray(input.steps)) return "INVALID_INPUT: phone_act needs steps: [...]";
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
function describeStep(name: string, input: Record<string, any>): string {
  switch (name) {
    case "phone_act": {
      const first = (input.steps as any[])?.[0] ?? {};
      if (first.open_app) return `Opening ${typeof first.open_app === "string" ? first.open_app : first.open_app.app}…`;
      if (first.open_url) return "Opening a link…";
      if (first.type) return "Typing…";
      if (first.read) return "Reading the list…";
      if (first.scroll) return "Scrolling…";
      return "Using your phone…";
    }
    case "phone_observe":
      return "Looking at the screen…";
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
