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
    // ?device=<id> is a linked computer; without it, the phone.
    const dev = new URL(request.url).searchParams.get("device") || PHONE;
    const device = await this.deviceById(dev);
    if (!device) return new Response(dev === PHONE ? "No phone paired" : "This computer isn't linked", { status: 403 });
    const pair = new WebSocketPair();
    const [client, server] = Object.values(pair);
    const nonce = randomHex(24);
    this.ctx.acceptWebSocket(server, [tag(dev)]);
    server.serializeAttachment({ authed: false, nonce, at: Date.now(), dev } satisfies Attachment);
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
      const dev = att.dev ?? PHONE;
      const device = await this.deviceById(dev);
      const ok = msg.type === "auth" && device && (await verifyDeviceSignature(device.publicKey, att.nonce, String(msg.sig ?? "")));
      if (!ok) {
        ws.close(4001, "authentication failed");
        return;
      }
      // One device, one live connection: drop any older socket of the same device.
      for (const other of this.ctx.getWebSockets(tag(dev))) {
        if (other !== ws && (other.deserializeAttachment() as Attachment).authed) other.close(4000, "replaced");
      }
      ws.serializeAttachment({ ...att, authed: true, at: Date.now() } satisfies Attachment);
      await this.ctx.storage.put(seenKey(dev), Date.now());
      ws.send(JSON.stringify({ type: "ready" }));
      // Sign-ins and "link this computer" are approved on the phone only.
      if (dev === PHONE) for (const a of await this.openApprovals()) ws.send(JSON.stringify(approvalMessage(a)));
      return;
    }

    // A computer may answer tool calls, and ask the phone a yes/no question
    // ("Let Pasiphae click Send in Outlook?"). Sign-ins and access stay with the phone.
    if ((att.dev ?? PHONE) !== PHONE) {
      if (msg.type === "ask") {
        await this.askPhone(ws, att.dev!, String(msg.id ?? ""), String(msg.title ?? ""), String(msg.detail ?? ""));
        return;
      }
      if (msg.type !== "result") return;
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
          if (a.ask) {
            // A computer's question: hand the answer straight back to it.
            await this.ctx.storage.delete(key);
            this.socketFor(a.ask.dev)?.send(JSON.stringify({ type: "ask_result", id: a.ask.id, approved: !!msg.approved }));
            break;
          }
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
    const att = ws.deserializeAttachment() as Attachment | null;
    if (att?.authed) await this.ctx.storage.put(seenKey(att.dev ?? PHONE), Date.now());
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

  private socketFor(dev: string): WebSocket | null {
    if (dev === PHONE) return this.phone();
    const live = this.ctx.getWebSockets(tag(dev)).filter((ws) => (ws.deserializeAttachment() as Attachment | null)?.authed);
    return live.at(-1) ?? null;
  }

  // ── linked computers ────────────────────────────────────────────────────

  private async deviceById(dev: string): Promise<Device | undefined> {
    return dev === PHONE ? this.device() : this.ctx.storage.get<Device>(`pc:${dev}`);
  }

  /** Linked computers, most recently linked first. */
  async computers(): Promise<Computer[]> {
    const all = await this.ctx.storage.list<Device>({ prefix: "pc:" });
    const out: (Computer & { pairedAt: number })[] = [];
    for (const [key, d] of all) {
      const id = key.slice(3);
      out.push({ id, name: d.name, online: !!this.socketFor(id), lastSeen: await this.ctx.storage.get<number>(seenKey(id)), pairedAt: d.pairedAt });
    }
    return out.sort((a, b) => b.pairedAt - a.pairedAt).map(({ pairedAt: _p, ...c }) => c);
  }

  /**
   * Which computer a pc_* call means: by name if given, else the only one, else
   * the only one online. Returns an error for the model if it can't tell.
   */
  async pickComputer(name?: string): Promise<Computer | { error: string }> {
    const list = await this.computers();
    if (list.length === 0) return { error: "NO_PC: no computer is linked. The user links one by running Pasiphae on that PC." };
    if (name) {
      const want = name.trim().toLowerCase();
      const hit = list.find((c) => c.name.toLowerCase() === want) ?? list.find((c) => c.name.toLowerCase().includes(want));
      return hit ?? { error: `NO_PC: no linked computer is called "${name}". Linked: ${list.map((c) => c.name).join(", ")}.` };
    }
    if (list.length === 1) return list[0];
    const online = list.filter((c) => c.online);
    if (online.length === 1) return online[0];
    return { error: `WHICH_PC: say which computer with "pc". Linked: ${list.map((c) => `${c.name}${c.online ? " (online)" : ""}`).join(", ")}.` };
  }

  /** "Link this computer": the phone shows the same number and you approve there. */
  async startPcLink(publicKey: string, name: string): Promise<{ id: string; code: string; online: boolean }> {
    if (!(await this.device())) throw new Error("Sign in to Pasiphae on your phone first, then link this computer.");
    if ((await this.openApprovals()).length >= 3) throw new Error("Too many pending requests for this phone. Try again in a few minutes.");
    if ((await this.ctx.storage.list({ prefix: "pc:" })).size >= MAX_COMPUTERS) throw new Error(`You can link up to ${MAX_COMPUTERS} computers. Unlink one first.`);
    const id = randomHex(16);
    const code = String(10 + Math.floor(Math.random() * 90));
    const a: Approval = { id, client: name, redirectHost: "computer", code, state: "pending", createdAt: Date.now(), pc: { id: randomHex(8), publicKey, name } };
    await this.ctx.storage.put(`approval:${id}`, a);
    this.phone()?.send(JSON.stringify(approvalMessage(a)));
    return { id, code, online: !!this.phone() };
  }

  /** Polled by the computer. Once the phone approves, the computer is linked. */
  async finishPcLink(id: string): Promise<{ state: "pending" | "expired" | "denied" } | { state: "linked"; device: string }> {
    const taken = await this.takeApproval(id);
    if (taken.kind === "pending") return { state: "pending" };
    if (taken.kind === "missing" || !taken.approval.pc) return { state: "expired" };
    if (taken.approval.state !== "approved") return { state: "denied" };
    const pc = taken.approval.pc;
    await this.ctx.storage.put(`pc:${pc.id}`, { publicKey: pc.publicKey, name: pc.name, pairedAt: Date.now() } satisfies Device);
    return { state: "linked", device: pc.id };
  }

  /**
   * A computer wants the user's OK for something. People carry their phone, not
   * their PC's screen, in their hand: the question goes to the phone. If the
   * phone isn't reachable the computer is told so, and asks on its own screen.
   */
  private async askPhone(pc: WebSocket, dev: string, askId: string, title: string, detail: string): Promise<void> {
    const phone = this.phone();
    if (!phone || !askId || (await this.openApprovals()).length >= 6) {
      pc.send(JSON.stringify({ type: "ask_result", id: askId, approved: false, unreachable: true }));
      return;
    }
    const name = (await this.ctx.storage.get<Device>(`pc:${dev}`))?.name ?? "your computer";
    const id = randomHex(16);
    const a: Approval = {
      id, client: name, redirectHost: "computer", state: "pending", createdAt: Date.now(),
      ask: { dev, id: askId, title: title.slice(0, 160), detail: `On ${name}.\n\n${detail}`.slice(0, 900) },
    };
    await this.ctx.storage.put(`approval:${id}`, a);
    phone.send(JSON.stringify(approvalMessage(a)));
  }

  /** Checks a linked computer's signature; returns the account's email ("" if unknown), or null if it doesn't check out. */
  async verifyComputer(dev: string, message: string, sig: string): Promise<string | null> {
    const pc = await this.ctx.storage.get<Device>(`pc:${dev}`);
    if (!pc || !(await verifyDeviceSignature(pc.publicKey, message, sig))) return null;
    return (await this.ctx.storage.get<string>("email")) ?? "";
  }

  async unlinkComputer(id: string): Promise<void> {
    await this.ctx.storage.delete([`pc:${id}`, seenKey(id)]);
    for (const ws of this.ctx.getWebSockets(tag(id))) ws.close(4002, "unlinked");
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
  /** Assistant runs in progress (in memory, like [stopped]). */
  private running = new Set<string>();

  beginRun(id: string): void {
    this.running.add(id);
  }

  /**
   * Stop: one run, or (no id: Stop pressed before the app learned the id) every
   * run in progress. The phone is told to halt at once too, so a batch it is in
   * the middle of ends now rather than when the run next checks.
   */
  stopRun(id?: string): void {
    for (const r of id ? [id] : this.running) this.stopped.add(r);
    this.phone()?.send(JSON.stringify({ type: "halt" }));
  }

  isStopped(id: string): boolean {
    return this.stopped.has(id);
  }

  endRun(id: string): void {
    this.stopped.delete(id);
    this.running.delete(id);
  }

  // ── A run in progress, saved as it goes. If the Worker dies mid-run (the app
  // went away and the platform cut it off), this is what's left: the next
  // request reads it, so "continue" knows where things stopped.

  async saveProgress(id: string, message: string, did: string[]): Promise<void> {
    await this.ctx.storage.put("progress", { id, message, did, at: Date.now() });
  }

  async clearProgress(id: string): Promise<void> {
    const p = await this.ctx.storage.get<{ id: string }>("progress");
    if (p?.id === id) await this.ctx.storage.delete("progress");
  }

  /** The run in progress right now (a step within [freshMs]), without taking it. */
  async activeRun(freshMs: number): Promise<{ id: string; message: string; did: string[] } | null> {
    const p = await this.ctx.storage.get<{ id: string; message: string; did: string[]; at: number }>("progress");
    if (!p || Date.now() - p.at > freshMs || this.stopped.has(p.id)) return null;
    return { id: p.id, message: p.message, did: p.did };
  }

  /** A run that went quiet (no step for [staleMs]) and never finished, handed over once. */
  async takeProgress(staleMs: number): Promise<{ message: string; did: string[]; at: number } | null> {
    const p = await this.ctx.storage.get<{ id: string; message: string; did: string[]; at: number }>("progress");
    if (!p || Date.now() - p.at < staleMs) return null;
    await this.ctx.storage.delete("progress");
    return p;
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

  /** Adds turns; returns the old ones that just fell off the end (to fold into the summary). */
  async chatAppend(turns: { role: "user" | "assistant"; text: string }[]): Promise<{ role: "user" | "assistant"; text: string }[]> {
    const chat = await this.chatHistory();
    chat.push(...turns);
    const dropped = chat.splice(0, Math.max(0, chat.length - CHAT_KEEP));
    await this.ctx.storage.put("chat", chat);
    return dropped;
  }

  /** What was said before the turns still kept: a short running summary. */
  async chatSummary(): Promise<string> {
    return (await this.ctx.storage.get<string>("chatSummary")) ?? "";
  }

  async setChatSummary(text: string): Promise<void> {
    await this.ctx.storage.put("chatSummary", text.trim().slice(0, SUMMARY_MAX));
  }

  // ── Skills: what Pasiphae learned about getting things done in an app. A "route"
  // worked; a "lesson" came from a run that failed or was stopped. Shown in the
  // app (What I learned), where the user can edit or remove any of them.

  async skills(): Promise<Skill[]> {
    return (await this.ctx.storage.get<Skill[]>("skills")) ?? [];
  }

  /** False when it's empty or already known. Each app keeps its newest few. */
  async addSkill(app: string, note: string, kind: Skill["kind"] = "route"): Promise<boolean> {
    const a = app.trim().slice(0, 40);
    const n = note.trim().slice(0, SKILL_NOTE_MAX);
    if (!a || !n) return false;
    const list = await this.skills();
    const same = (s: Skill) => s.app.toLowerCase() === a.toLowerCase();
    if (list.some((s) => same(s) && s.note.toLowerCase() === n.toLowerCase())) return false;
    list.push({ app: a, note: n, kind, at: Date.now() });
    const mine = list.filter(same);
    if (mine.length > SKILLS_PER_APP) list.splice(list.indexOf(mine[0]), 1);
    await this.ctx.storage.put("skills", list.slice(-SKILLS_MAX));
    return true;
  }

  async editSkill(index: number, note: string): Promise<boolean> {
    const list = await this.skills();
    const n = note.trim().slice(0, SKILL_NOTE_MAX);
    if (!Number.isInteger(index) || index < 0 || index >= list.length || !n) return false;
    list[index] = { ...list[index], note: n };
    await this.ctx.storage.put("skills", list);
    return true;
  }

  async removeSkill(index: number): Promise<boolean> {
    const list = await this.skills();
    if (!Number.isInteger(index) || index < 0 || index >= list.length) return false;
    list.splice(index, 1);
    await this.ctx.storage.put("skills", list);
    return true;
  }

  // ── Jobs: a short log of what was asked and done, so "that bakery from last
  // week" can be found again. Trimmed hard: it is a memory aid, not a transcript.

  async logJob(job: { asked: string; did: string[]; reply: string; outcome: Job["outcome"] }): Promise<void> {
    const list = (await this.ctx.storage.get<Job[]>("jobs")) ?? [];
    list.push({ at: Date.now(), asked: job.asked.slice(0, 200), did: job.did.join("; ").slice(0, 300), reply: job.reply.slice(0, 300), outcome: job.outcome });
    await this.ctx.storage.put("jobs", list.slice(-JOBS_MAX));
  }

  /** Past jobs matching the words in [query], best match first, then newest. No words: the newest. */
  async findJobs(query: string, max = 5): Promise<Job[]> {
    const list = (await this.ctx.storage.get<Job[]>("jobs")) ?? [];
    const words = [...new Set(query.toLowerCase().match(/[\p{L}\p{N}]{3,}/gu) ?? [])];
    if (!words.length) return list.slice(-max).reverse();
    return list
      .map((j) => {
        const hay = `${j.asked} ${j.did} ${j.reply}`.toLowerCase();
        return { j, score: words.filter((w) => hay.includes(w)).length };
      })
      .filter((x) => x.score > 0)
      .sort((a, b) => b.score - a.score || b.j.at - a.j.at)
      .slice(0, max)
      .map((x) => x.j);
  }

  /** Everything the assistant reads before a request, in one trip. */
  async brief(): Promise<{ profile: string[]; skills: Skill[]; summary: string; hasPc: boolean }> {
    const [profile, skills, summary, computers] = await Promise.all([this.profile(), this.skills(), this.chatSummary(), this.computers()]);
    return { profile, skills, summary, hasPc: computers.length > 0 };
  }

  async editProfile(index: number, note: string): Promise<boolean> {
    const list = await this.profile();
    const n = note.trim().slice(0, PROFILE_NOTE_MAX);
    if (!Number.isInteger(index) || index < 0 || index >= list.length || !n) return false;
    list[index] = n;
    await this.ctx.storage.put("profile", list);
    return true;
  }

  /** A spoken answer waiting to be fetched (one use, a couple of minutes). */
  private speech = new Map<string, { text: string; voice: string; rate: number; at: number }>();

  putSpeech(id: string, text: string, voice: string, rate = 1): void {
    const now = Date.now();
    for (const [k, v] of this.speech) if (now - v.at > 120_000) this.speech.delete(k);
    this.speech.set(id, { text, voice, rate, at: now });
  }

  // ── Profile: the long memory of who the user is (people, projects, how to help).
  // Kept here, not on the phone, so it has room for everything, works while the
  // phone is offline, and is shared by the assistant and every Claude connector.

  async profile(): Promise<string[]> {
    return (await this.ctx.storage.get<string[]>("profile")) ?? [];
  }

  /** Adds one note per line; exact repeats are skipped. Returns how many were added. */
  async addProfile(text: string): Promise<number> {
    const list = await this.profile();
    let added = 0;
    for (const raw of text.split("\n")) {
      const note = raw.trim().slice(0, PROFILE_NOTE_MAX);
      if (!note || list.includes(note)) continue;
      if (list.length >= PROFILE_MAX) throw new Error(`The profile is full (${PROFILE_MAX} notes). Remove some first.`);
      list.push(note);
      added++;
    }
    if (added) await this.ctx.storage.put("profile", list);
    return added;
  }

  async removeProfile(index: number): Promise<string | null> {
    const list = await this.profile();
    if (!Number.isInteger(index) || index < 0 || index >= list.length) return null;
    const [gone] = list.splice(index, 1);
    await this.ctx.storage.put("profile", list);
    return gone;
  }

  takeSpeech(id: string): { text: string; voice: string; rate: number } | null {
    const s = this.speech.get(id);
    this.speech.delete(id);
    return s && Date.now() - s.at < 120_000 ? { text: s.text, voice: s.voice, rate: s.rate } : null;
  }

  async chatClear(): Promise<void> {
    await this.ctx.storage.delete(["chat", "chatSummary"]);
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
  async run(tool: string, args: unknown, waitMs = 50_000, dev: string = PHONE): Promise<RunOutcome> {
    const ws = this.socketFor(dev);
    if (!ws && dev !== PHONE) {
      const seen = await this.ctx.storage.get<number>(seenKey(dev));
      return { kind: "offline", message: `That computer isn't connected (${seen ? `last seen ${new Date(seen).toISOString()}` : "never connected"}).` };
    }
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
  const base = { type: "approval", id: a.id, client: a.client, redirect_host: a.redirectHost, created_at: a.createdAt, code: a.code };
  if (a.ask) return { ...base, title: a.ask.title, detail: a.ask.detail, kind: "action" };
  if (!a.pc) return base;
  // Newer apps show these words; older ones fall back to the sign-in wording.
  return {
    ...base,
    title: `Link the computer “${a.pc.name}”?`,
    detail:
      `Number on the computer: ${a.code}. Only approve if it matches.\n\n` +
      "Pasiphae will be able to see and use that computer for you, with its own safety rules. Only approve if you just started linking it.",
  };
}

/** The phone's device id. Computers get random ids. */
const PHONE = "phone";
const MAX_COMPUTERS = 5;
/** About 60 KB at most: room for a whole life, still cheap once cached. */
const CHAT_KEEP = 12; // turns kept word for word; older ones live on in the summary
const SUMMARY_MAX = 1500;
const SKILLS_MAX = 80;
const SKILLS_PER_APP = 8;
const SKILL_NOTE_MAX = 240;
const JOBS_MAX = 100;

export interface Skill {
  app: string;
  note: string;
  kind: "route" | "lesson";
  at: number;
}

export interface Job {
  at: number;
  asked: string;
  did: string;
  reply: string;
  outcome: "done" | "failed" | "stopped";
}

const PROFILE_MAX = 300;
const PROFILE_NOTE_MAX = 400;
const tag = (dev: string) => (dev === PHONE ? "phone" : `pc:${dev}`);
const seenKey = (dev: string) => (dev === PHONE ? "lastSeen" : `seen:${dev}`);

export interface Computer {
  id: string;
  name: string;
  online: boolean;
  lastSeen?: number;
}

interface Attachment {
  authed: boolean;
  nonce: string;
  at: number;
  /** Which device this socket is: "phone" (default) or a computer's id. */
  dev?: string;
}

interface Device {
  publicKey: string;
  name: string;
  pairedAt: number;
}

export interface Approval {
  id: string;
  /** Present for app sign-ins (OAuth); absent for "link this computer". */
  authRequest?: AuthRequest;
  /** Present for a computer's yes/no question (the answer goes back to that computer). */
  ask?: { dev: string; id: string; title: string; detail: string };
  /** Present for "link this computer". */
  pc?: { id: string; publicKey: string; name: string };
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
