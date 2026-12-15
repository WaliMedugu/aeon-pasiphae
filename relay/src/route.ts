// Which brain a request gets. Most of the cost and the wait is decided here,
// before the first model call: a quick request goes to the small model with no
// advisor; a big job gets more thought.

import type { Env } from "./env";

/** The small model: quick requests, and the notes Pasiphae writes for itself. */
export const FAST_MODEL = "claude-haiku-5-5";

export type Size = "quick" | "normal" | "big";

export const MAIN_MODEL = "claude-sonnet-5-5";
/** A quick request that hasn't finished after this many turns wasn't quick: the main model takes over. */
export const QUICK_TURNS = 3;

// One obvious action, or a simple look. Kept strict on purpose: a real task sent
// to the small model costs three fumbled turns before the main model takes over.
const QUICK = /^(please\s+)?(open|launch|start|go (back|home)|back|home|scroll (up|down)|close (this|it)|pause|resume|what('?s| is) on (my|the) screen|what app is this|what time is it)\b/;
// Anything that leaves the phone in someone else's hands, or can't be taken back, is never quick.
const WEIGHTY = /\b(send|message|text|reply|post|email|call|pay|buy|order|delete|remove|share|book|transfer)\b/;
// Open-ended goals: the assistant has to research, decide and work through a list.
const OPEN_ENDED = /\b(find (me )?(new |some )?(clients|leads|customers|businesses|people)|follow up|outreach|research|compare|every(one| one)?|each of|all (of )?(my|the|these|those))\b/;
// Drawing and art: it has to design the picture (SVG curves) before a stroke, so it gets more thought.
const ARTISTIC = /\b(draw|drawing|sketch|paint|doodle|illustrate|art|artistic|portrait)\b/;
// Words that join one part of a request to the next.
const JOINS = /\b(and then|after that|then|and also|and|also|plus)\b|[;,]/g;
const PICKING_UP = /^(continue|carry on|go on|keep going|resume|again|retry|try again)\b/;

/**
 * How big is this request?
 *  - "quick": one obvious action or a simple look ("open TikTok", "go back", "what's on my screen").
 *  - "big": three or more parts, two or more apps, both devices, or open-ended ("find me clients").
 *  - "normal": everything else, and whenever unsure.
 * [message] is their words; [followUp] is true when it answers something the
 * assistant just asked or continues a job ("continue", "the second one").
 */
export function classify(message: string, followUp: boolean): Size {
  const m = message.toLowerCase().trim();
  const words = m.split(/\s+/).filter(Boolean).length;
  const parts = (m.match(JOINS)?.length ?? 0) + 1;
  const bothDevices = /\b(pc|computer|laptop|desktop)\b/.test(m) && /\bphone\b/.test(m);
  if (OPEN_ENDED.test(m) || ARTISTIC.test(m) || bothDevices || parts >= 3 || words > 45) return "big";
  // An answer to its question, or "continue": short words, but part of a larger job.
  if (followUp || PICKING_UP.test(m)) return "normal";
  if (words <= 6 && parts === 1 && QUICK.test(m) && !WEIGHTY.test(m)) return "quick";
  return "normal";
}

export interface Route {
  size: Size;
  model: string;
  effort: "low" | "medium" | "high";
  /** Offer the advisor (a bigger model, for plans)? */
  advise: boolean;
}

/** An ASSISTANT_MODEL override wins: then only effort changes with size. */
export function routeFor(size: Size, env: Env): Route {
  const main = env.ASSISTANT_MODEL || MAIN_MODEL;
  const base = (env.ASSISTANT_EFFORT || "low") as Route["effort"];
  const sonnet = main.startsWith("claude-sonnet-5-5");
  if (size === "quick") return { size, model: sonnet ? env.ASSISTANT_FAST_MODEL || FAST_MODEL : main, effort: "low", advise: false };
  if (size === "big") return { size, model: main, effort: base === "low" ? "medium" : base, advise: sonnet };
  return { size, model: main, effort: base, advise: sonnet };
}
