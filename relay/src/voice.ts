// Voice input: the app streams microphone audio here (16 kHz 16-bit mono PCM)
// and gets words back live. Deepgram Flux (on Workers AI) does the listening:
// accurate transcripts every ~250 ms and built-in end-of-turn detection, so it
// knows when you've finished a thought, not just when you paused.

import { bearer, userFromToken } from "./accounts";
import type { Env } from "./env";

/** One take is a spoken request, not a meeting. */
const MAX_TAKE_MS = 90_000;

export async function handleVoice(request: Request, env: Env): Promise<Response> {
  if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") return new Response("Expected a WebSocket", { status: 426 });
  if (!env.AI) return new Response("Voice isn't enabled on this server.", { status: 503 });
  const user = await userFromToken(env, bearer(request));
  if (!user) return new Response("Sign in again.", { status: 401 });

  // Flux end-of-turn: a little more certainty than default so mid-thought pauses
  // don't cut you off; still ends 5 s after you stop if it can't tell.
  const ai = (await env.AI.run(
    "@cf/deepgram/flux",
    { encoding: "linear16", sample_rate: "16000", eot_threshold: "0.8", eot_timeout_ms: "5000" },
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
