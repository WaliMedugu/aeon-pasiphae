import { DurableObject } from "cloudflare:workers";
import { getOAuthApi, type AuthRequest } from "@cloudflare/workers-oauth-provider";
import { randomHex, verifyDeviceSignature } from "./crypto";
import { OWNER, type Env } from "./env";
import { helperOAuthOptions } from "./oauth";

/**
 * One per owner. Holds the phone's WebSocket (hibernating between messages),
 * forwards tool calls to it, and keeps sign-in approvals until the phone answers.
 *
 * Phone protocol (JSON text frames):
 *   relay → phone  {type:"challenge", nonce}        on connect
 *   phone → relay  {type:"auth", sig}               DER ECDSA over nonce, Keystore key
 *   relay → phone  {type:"ready"} | close 4001       auth result
 *   relay → phone  {type:"call", id, tool, args}    a tool call from Claude
 *   phone → relay  {type:"result", id, body}        the phone Dispatcher's response
 *   relay → phone  {type:"approval", id, client, redirect_host}
 *   phone → relay  {type:"approval_result", id, approved}
 *   phone → relay  {type:"grants", req} / {type:"revoke", req, grant_id}  manage access
 */
export class PhoneHub extends DurableObject<Env> {
  /** Calls waiting for the phone. In memory: the DO stays awake while a caller awaits. */
  private pending = new Map<string, (body: PhoneBody) => void>();
  /** Results that arrived after the caller gave up waiting (fetch with phone_result). */
  private late = new Map<string, { body: PhoneBody; at: number }>();

  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
  }

  // ── phone connection ────────────────────────────────────────────────────

  async fetch(request: Request): Promise<Response> {
    if (request.headers.get("Upgrade") !== "websocket") return new Response("Expected WebSocket", { status: 426 });
    const device = await this.device();
    if (!device) return new Response("No phone paired", { status: 403 });
    const pair = new WebSocketPair();
    const [client, server] = Object.values(pair);
    const nonce = randomHex(24);
    this.ctx.acceptWebSocket(server, ["phone"]);
    server.serializeAttachment({ authed: false, nonce, at: Date.now() } satisfies Attachment);
    server.send(JSON.stringify({ type: "challenge", nonce }));
    return new Response(null, { status: 101, webSocket: client });
  }

  async webSocketMessage(ws: WebSocket, raw: string | ArrayBuffer): Promise<void> {
    let msg: any;
    try {
      msg = JSON.parse(typeof raw === "string" ? raw : new TextDecoder().decode(raw));
    } catch {
      return;
    }
    const att = ws.deserializeAttachment() as Attachment;

    if (!att.authed) {
      const device = await this.device();
      const ok = msg.type === "auth" && device && (await verifyDeviceSignature(device.publicKey, att.nonce, String(msg.sig ?? "")));
      if (!ok) {
        ws.close(4001, "authentication failed");
        return;
      }
      // One phone, one live connection: drop any older socket.
      for (const other of this.ctx.getWebSockets("phone")) {
        if (other !== ws && (other.deserializeAttachment() as Attachment).authed) other.close(4000, "replaced");
      }
      ws.serializeAttachment({ ...att, authed: true, at: Date.now() } satisfies Attachment);
      await this.ctx.storage.put("lastSeen", Date.now());
      ws.send(JSON.stringify({ type: "ready" }));
      for (const a of await this.openApprovals()) ws.send(JSON.stringify(approvalMessage(a)));
      return;
    }

    switch (msg.type) {
      case "result": {
        const body = msg.body as PhoneBody;
        const resolve = this.pending.get(msg.id);
        if (resolve) {
          this.pending.delete(msg.id);
          resolve(body);
        } else {
          this.late.set(msg.id, { body, at: Date.now() });
        }
        break;
      }
      case "approval_result": {
        const key = `approval:${msg.id}`;
        const a = await this.ctx.storage.get<Approval>(key);
        if (a && a.state === "pending") {
          a.state = msg.approved ? "approved" : "denied";
          await this.ctx.storage.put(key, a);
        }
        break;
      }
      case "grants": {
        const api = getOAuthApi(helperOAuthOptions, this.env);
        const list = await api.listUserGrants(await this.owner());
        const clients = await Promise.all(list.items.map((g) => api.lookupClient(g.clientId)));
        ws.send(
          JSON.stringify({
            type: "grants",
            req: msg.req,
            grants: list.items.map((g, i) => ({
              id: g.id,
              client: clients[i]?.clientName ?? g.clientId,
              created_at: g.createdAt,
            })),
          }),
        );
        break;
      }
      case "revoke": {
        await getOAuthApi(helperOAuthOptions, this.env).revokeGrant(String(msg.grant_id), await this.owner());
        ws.send(JSON.stringify({ type: "revoked", req: msg.req, grant_id: msg.grant_id }));
        break;
      }
    }
  }

  async webSocketClose(ws: WebSocket, code: number): Promise<void> {
    if ((ws.deserializeAttachment() as Attachment | null)?.authed) await this.ctx.storage.put("lastSeen", Date.now());
    try {
      ws.close(code, "closing");
    } catch {
      // already closed
    }
  }

  private phone(): WebSocket | null {
    const live = this.ctx
      .getWebSockets("phone")
      .filter((ws) => (ws.deserializeAttachment() as Attachment | null)?.authed);
    return live.at(-1) ?? null;
  }

  // ── pairing ─────────────────────────────────────────────────────────────

  private device(): Promise<Device | undefined> {
    return this.ctx.storage.get<Device>("device");
  }

  async pairDevice(publicKey: string, name: string, ownerId: string = OWNER, email = ""): Promise<void> {
    await this.ctx.storage.put("device", { publicKey, name, pairedAt: Date.now() } satisfies Device);
    await this.ctx.storage.put("owner", ownerId);
    if (email) await this.ctx.storage.put("email", email);
    for (const ws of this.ctx.getWebSockets("phone")) ws.close(4002, "re-paired");
  }

  /** The account this hub belongs to: the Supabase user id, or "owner" when self-hosted. */
  private async owner(): Promise<string> {
    return (await this.ctx.storage.get<string>("owner")) ?? OWNER;
  }

  // ── built-in assistant quota (free beta) ────────────────────────────────

  /** Counts one assistant request; false once today's limit is used up. */
  /** Assistant runs that were asked to stop (in memory: runs live seconds to minutes). */
  private stopped = new Set<string>();

  stopRun(id: string): void {
    this.stopped.add(id);
  }

  isStopped(id: string): boolean {
    return this.stopped.has(id);
  }

  endRun(id: string): void {
    this.stopped.delete(id);
  }

  /** The app went away mid-run: hand the answer to the phone as a notification. */
  deliverReply(text: string): boolean {
    const ws = this.phone();
    if (!ws) return false;
    ws.send(JSON.stringify({ type: "assistant_reply", text }));
    return true;
  }

  /**
   * The assistant's conversation, kept here so the app and the power-button bar
   * share one memory, including what Pasiphae actually did.
   */
  async chatHistory(): Promise<{ role: "user" | "assistant"; text: string }[]> {
    return (await this.ctx.storage.get<{ role: "user" | "assistant"; text: string }[]>("chat")) ?? [];
  }

  async chatAppend(turns: { role: "user" | "assistant"; text: string }[]): Promise<void> {
    const chat = await this.chatHistory();
    chat.push(...turns);
    await this.ctx.storage.put("chat", chat.slice(-16));
  }

  /** A spoken answer waiting to be fetched (one use, a couple of minutes). */
  private speech = new Map<string, { text: string; voice: string; at: number }>();

  putSpeech(id: string, text: string, voice: string): void {
    const now = Date.now();
    for (const [k, v] of this.speech) if (now - v.at > 120_000) this.speech.delete(k);
    this.speech.set(id, { text, voice, at: now });
  }

  takeSpeech(id: string): { text: string; voice: string } | null {
    const s = this.speech.get(id);
    this.speech.delete(id);
    return s && Date.now() - s.at < 120_000 ? { text: s.text, voice: s.voice } : null;
  }

  async chatClear(): Promise<void> {
    await this.ctx.storage.delete("chat");
  }

  async takeAssistantQuota(limit: number): Promise<{ ok: boolean; used: number; limit: number }> {
    const day = new Date().toISOString().slice(0, 10);
    const key = `quota:${day}`;
    const used = (await this.ctx.storage.get<number>(key)) ?? 0;
    if (used >= limit) return { ok: false, used, limit };
    await this.ctx.storage.put(key, used + 1);
    return { ok: true, used: used + 1, limit };
  }

  async status(): Promise<{ paired: boolean; online: boolean; device?: string; lastSeen?: number }> {
    const device = await this.device();
    return {
      paired: !!device,
      online: !!this.phone(),
      device: device?.name,
      lastSeen: await this.ctx.storage.get<number>("lastSeen"),
    };
  }

  // ── tool calls ──────────────────────────────────────────────────────────

  /**
   * Send a tool call to the phone and wait up to `waitMs`. If the phone is slower
   * (a long batch), the caller gets `running` and can fetch the result later with
   * `result(id)`; the work is never re-sent, so it never runs twice.
   */
  async run(tool: string, args: unknown, waitMs = 50_000): Promise<RunOutcome> {
    const ws = this.phone();
    if (!ws) {
      const s = await this.status();
      const seen = s.lastSeen ? `last seen ${new Date(s.lastSeen).toISOString()}` : "never connected";
      return { kind: "offline", message: s.paired ? `The phone isn't connected (${seen}).` : "No phone is paired yet." };
    }
    const id = crypto.randomUUID();
    const done = new Promise<PhoneBody>((resolve) => this.pending.set(id, resolve));
    ws.send(JSON.stringify({ type: "call", id, tool, args }));
    const timeout = new Promise<null>((r) => setTimeout(() => r(null), waitMs));
    const body = await Promise.race([done, timeout]);
    if (body === null) {
      // Keep listening: the late result is stored when it arrives.
      this.pending.delete(id);
      done.then((b) => this.late.set(id, { body: b, at: Date.now() }));
      return { kind: "running", id };
    }
    return { kind: "done", body };
  }

  async result(id: string): Promise<RunOutcome> {
    this.gcLate();
    const hit = this.late.get(id);
    if (hit) {
      this.late.delete(id);
      return { kind: "done", body: hit.body };
    }
    return { kind: "running", id };
  }

  private gcLate() {
    const cutoff = Date.now() - 10 * 60_000;
    for (const [k, v] of this.late) if (v.at < cutoff) this.late.delete(k);
  }

  // ── sign-in approvals (OAuth consent happens on the phone) ──────────────

  async createApproval(authRequest: AuthRequest, client: string, redirectHost: string, code?: string): Promise<string> {
    // Don't let anyone flood a phone with prompts by typing its owner's email.
    if ((await this.openApprovals()).length >= 3) throw new Error("Too many pending sign-ins for this phone. Try again in a few minutes.");
    const id = randomHex(16);
    const a: Approval = { id, authRequest, client, redirectHost, code, state: "pending", createdAt: Date.now() };
    await this.ctx.storage.put(`approval:${id}`, a);
    this.phone()?.send(JSON.stringify(approvalMessage(a)));
    return id;
  }

  /** Returns the approval once; a decided approval is deleted when read, so it can't be replayed. */
  async takeApproval(id: string): Promise<TakenApproval> {
    const key = `approval:${id}`;
    const a = await this.ctx.storage.get<Approval>(key);
    if (!a || Date.now() - a.createdAt > APPROVAL_TTL_MS) {
      if (a) await this.ctx.storage.delete(key);
      return { kind: "missing" };
    }
    if (a.state === "pending") return { kind: "pending", online: !!this.phone() };
    await this.ctx.storage.delete(key);
    return { kind: "decided", approval: a };
  }

  private async openApprovals(): Promise<Approval[]> {
    const all = await this.ctx.storage.list<Approval>({ prefix: "approval:" });
    return [...all.values()].filter((a) => a.state === "pending" && Date.now() - a.createdAt < APPROVAL_TTL_MS);
  }
}

const APPROVAL_TTL_MS = 5 * 60_000;

function approvalMessage(a: Approval) {
  return { type: "approval", id: a.id, client: a.client, redirect_host: a.redirectHost, created_at: a.createdAt, code: a.code };
}

interface Attachment {
  authed: boolean;
  nonce: string;
  at: number;
}

interface Device {
  publicKey: string;
  name: string;
  pairedAt: number;
}

export interface Approval {
  id: string;
  authRequest: AuthRequest;
  client: string;
  redirectHost: string;
  /** Number shown on the sign-in page and on the phone: they must match. */
  code?: string;
  state: "pending" | "approved" | "denied";
  createdAt: number;
}

/** The phone Dispatcher's response: {ok, result} or {ok:false, error:{code,message}}. */
export interface PhoneBody {
  ok: boolean;
  result?: any;
  error?: { code: string; message: string };
  ms?: number;
}

export type TakenApproval =
  | { kind: "pending"; online: boolean }
  | { kind: "missing" }
  | { kind: "decided"; approval: Approval };

export type RunOutcome =
  | { kind: "done"; body: PhoneBody }
  | { kind: "running"; id: string }
  | { kind: "offline"; message: string };
