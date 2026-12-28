/**
 * Session Watch relay: a dumb pipe between an iPhone and its Mac when neither can reach the other
 * directly. Both ends dial out to here. Every byte that crosses is end-to-end encrypted by the apps
 * (see docs/specs/2026-10-02-relay-design.md); this Worker never sees keys, tokens or chat content.
 *
 *   GET /v1/mac/:macId          Mac control socket (one per Mac), Authorization: Bearer <macSecret>
 *   GET /v1/mac/:macId/:sid     Mac data socket for one phone stream, same secret
 *   GET /v1/phone/:macId        one phone stream (?presence=1: the long "mac offline;since=…;why=…" reason, src/presence.ts)
 *   POST /v1/push/:macId        a push for one of the Mac's iPhones, same secret; its content is sealed too (src/push.ts)
 *   GET /v1/metrics             counters (no content, no ids), Authorization: Bearer <METRICS_TOKEN>
 *   GET /app/v1/manifest.json   app versions + announcements (src/app.ts, app/manifest.json), public, 5 min cache
 *   GET /health
 */

import { DurableObject } from "cloudflare:workers";
import { RelayMetrics, type Counter, type Counts } from "./metrics";
import { appManifest } from "./app";
import { macGoneClose, offlineReason, parseAway, type Away, type Presence } from "./presence";
import { frameSizeBucket } from "./sizes";
import { apnsRequest, MAX_BODY, MinuteLimit, PUSHES_PER_MIN, type ApnsRequest } from "./push";
import { PushSigner, type SignerEnv } from "./signer";
import MANIFEST from "../app/manifest.json";

export { RelayMetrics, PushSigner };

export interface Env extends SignerEnv {
  SIGNER: DurableObjectNamespace<PushSigner>;
  /** The iPhone app's bundle id. */
  APNS_TOPIC?: string;
  /** Tests only (.dev.vars): where to send instead of Apple, e.g. http://127.0.0.1:9797. */
  APNS_ORIGIN?: string;
  ROOM: DurableObjectNamespace<MacRoom>;
  METRICS: DurableObjectNamespace<RelayMetrics>;
  /** Wrangler secret. Unset: /v1/metrics answers 404. */
  METRICS_TOKEN?: string;
  CF_VERSION_METADATA?: WorkerVersionMetadata;
}

const MAC_ID = /^[a-z2-7]{26}$/;
const SID = /^[0-9a-f]{16}$/;
const MAX_FRAME = 1 << 20;
const MAX_STREAMS = 32;
const PHONE_CONNECTS_PER_MIN = 60;
const ATTACH_TIMEOUT_MS = 15_000;
const MAX_PENDING_BYTES = 1500; // pending frames live in the socket attachment (2 KB cap)
const METRICS_FLUSH_MS = 5_000; // short enough to land before an idle room hibernates (~10 s)

export default {
  async fetch(req: Request, env: Env): Promise<Response> {
    const url = new URL(req.url);
    const p = url.pathname.split("/").filter(Boolean);
    if (p.length === 1 && p[0] === "health") return new Response("ok\n");
    if (p.length === 2 && p[0] === "v1" && p[1] === "metrics") return metrics(req, env);
    if (p.length === 3 && p[0] === "app" && p[1] === "v1" && p[2] === "manifest.json") return appManifest(req, MANIFEST);
    if (p[0] !== "v1" || p.length < 3 || !MAC_ID.test(p[2])) return new Response("not found\n", { status: 404 });
    if (p[1] === "push" && p.length === 3) {
      if (req.method !== "POST") return new Response("method not allowed\n", { status: 405 });
      return env.ROOM.get(env.ROOM.idFromName(p[2])).fetch(req);
    }
    const valid =
      (p[1] === "mac" && (p.length === 3 || (p.length === 4 && SID.test(p[3])))) ||
      (p[1] === "phone" && p.length === 3);
    if (!valid) return new Response("not found\n", { status: 404 });
    if (req.headers.get("Upgrade")?.toLowerCase() !== "websocket") {
      return new Response("expected websocket\n", { status: 426 });
    }
    return env.ROOM.get(env.ROOM.idFromName(p[2])).fetch(req);
  },
} satisfies ExportedHandler<Env>;

async function metrics(req: Request, env: Env): Promise<Response> {
  if (!env.METRICS_TOKEN) return new Response("not found\n", { status: 404 });
  if (req.method !== "GET") return new Response("method not allowed\n", { status: 405 });
  const m = /^Bearer (\S+)$/.exec(req.headers.get("Authorization") ?? "");
  if (!m || !timingSafeEqual(await sha256(m[1]), await sha256(env.METRICS_TOKEN))) {
    return new Response("unauthorized\n", { status: 401, headers: { "WWW-Authenticate": "Bearer" } });
  }
  const body = await metricsStub(env).read(versionId(env));
  return Response.json(body, { headers: { "Cache-Control": "no-store" } });
}

function metricsStub(env: Env) {
  return env.METRICS.get(env.METRICS.idFromName("metrics"));
}

function versionId(env: Env): string {
  return env.CF_VERSION_METADATA?.id || "dev";
}

type Role = "ctrl" | "p" | "m";
interface Attachment {
  role: Role;
  sid?: string;
  opened?: number;   // phone: when the stream was opened
  attached?: boolean; // phone: the Mac's data socket has joined
  pending?: string[]; // phone: base64 frames sent before the Mac joined
  ended?: boolean;    // phone: counted in streams_closed
  detailed?: boolean; // phone: understands the long offline reason (?presence=1)
}

/** One per Mac. Holds the Mac's control socket and pairs phone streams with Mac data sockets. */
export class MacRoom extends DurableObject<Env> {
  private connects: number[] = [];
  /** Counted since the last flush; sent to RelayMetrics in one batch by the alarm. */
  private counts: Counts = {};
  private flushAt = 0;

  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    ctx.setWebSocketAutoResponse(new WebSocketRequestResponsePair('{"t":"ping"}', '{"t":"pong"}'));
  }

  async fetch(req: Request): Promise<Response> {
    const p = new URL(req.url).pathname.split("/").filter(Boolean);
    if (p[1] === "push") return this.push(req);
    if (p[1] === "phone") return this.phone(new URL(req.url).searchParams.get("presence") === "1");
    if (!(await this.authorized(req))) return this.refuse("auth_failures", 4401, "bad mac secret");
    return p.length === 3 ? this.control() : this.data(p[3]);
  }

  // MARK: Push

  private pushes = new MinuteLimit(PUSHES_PER_MIN);

  /**
   * Answers `{status, reason?}` with Apple's own status when Apple was asked; the relay's refusals are HTTP errors:
   * 400 bad request, 401 wrong secret, 413 too big, 429 too many, 502 Apple not reached, 503 no key here.
   */
  private async push(req: Request): Promise<Response> {
    const refuse = (c: Counter, status: number, reason: string) => {
      this.count(c);
      return Response.json({ reason }, { status });
    };
    if (!(await this.authorized(req))) return refuse("auth_failures", 401, "bad mac secret");
    if (!this.pushes.allow(Date.now())) return refuse("err_push_rate_limited", 429, "too many pushes");
    if (Number(req.headers.get("Content-Length") ?? 0) > MAX_BODY) return refuse("err_push_bad_request", 413, "too large");
    const raw = await req.text();
    if (raw.length > MAX_BODY) return refuse("err_push_bad_request", 413, "too large");
    const r = apnsRequest(raw, this.env.APNS_TOPIC ?? "");
    if (typeof r === "string") return refuse("err_push_bad_request", 400, r);

    const signer = this.env.SIGNER.get(this.env.SIGNER.idFromName("apns"));
    try {
      let token = await signer.token();
      if (!token || !this.env.APNS_TOPIC) return refuse("err_push_unavailable", 503, "no push key");
      let a = await this.askApple(r, token);
      if (a.reason === "ExpiredProviderToken" || a.reason === "InvalidProviderToken") {
        const fresh = await signer.token(token);
        if (fresh && fresh !== token) a = await this.askApple(r, (token = fresh));
      }
      this.count(a.status === 200 ? "push_sent" : "push_refused");
      return Response.json(a);
    } catch {
      return refuse("err_push_unreachable", 502, "couldn't reach Apple");
    }
  }

  private async askApple(r: ApnsRequest, token: string): Promise<{ status: number; reason?: string }> {
    const res = await fetch((this.env.APNS_ORIGIN ?? `https://${r.host}`) + r.path, {
      method: "POST",
      headers: { ...r.headers, authorization: `bearer ${token}` },
      body: r.body,
      signal: AbortSignal.timeout(10_000),
    });
    const text = await res.text();
    if (res.status === 200) return { status: 200 };
    let reason: string | undefined;
    try {
      reason = (JSON.parse(text) as { reason?: string }).reason;
    } catch {
      // no body
    }
    return { status: res.status, reason };
  }

  // MARK: Connections

  private async control(): Promise<Response> {
    for (const old of this.ctx.getWebSockets("ctrl")) {
      this.count("mac_replaced");
      safeClose(old, 4409, "replaced");
    }
    await this.ctx.storage.delete(["away", "lastSeen"]); // the Mac is back
    this.count("mac_connects");
    const [client, server] = pair();
    this.ctx.acceptWebSocket(server, ["ctrl"]);
    server.serializeAttachment({ role: "ctrl" } satisfies Attachment);
    return upgrade(client);
  }

  /** `detailed`: the phone understands the long offline reason (older phones match "mac offline" exactly). */
  private async phone(detailed: boolean): Promise<Response> {
    const ctrl = this.ctx.getWebSockets("ctrl")[0];
    // A Mac that said it is going away is offline even if its socket hasn't finished closing.
    const presence = await this.ctx.storage.get<Away | number>(["away", "lastSeen"]);
    const away = presence.get("away") as Away | undefined;
    if (!ctrl || away) {
      const lastSeen = presence.get("lastSeen") as number | undefined;
      return this.refuse("err_mac_offline", 4404, offlineReason({ away, lastSeen }, detailed));
    }
    const now = Date.now();
    this.connects = this.connects.filter((t) => now - t < 60_000);
    if (this.connects.length >= PHONE_CONNECTS_PER_MIN) return this.refuse("err_rate_limited", 4429, "too many connections");
    if (this.ctx.getWebSockets("p").length >= MAX_STREAMS) return this.refuse("err_too_many_streams", 4429, "too many streams");
    this.connects.push(now);
    this.count("streams_opened");

    const sid = randomHex(8);
    const [client, server] = pair();
    this.ctx.acceptWebSocket(server, ["p", `p:${sid}`]);
    server.serializeAttachment({ role: "p", sid, opened: now, attached: false, pending: [], detailed } satisfies Attachment);
    ctrl.send(JSON.stringify({ t: "open", sid }));
    this.wakeAt(now + ATTACH_TIMEOUT_MS);
    return upgrade(client);
  }

  private data(sid: string): Response {
    const phone = this.ctx.getWebSockets(`p:${sid}`)[0];
    if (!phone) return this.refuse("err_no_such_stream", 4404, "no such stream");
    const att = phone.deserializeAttachment() as Attachment;
    if (att.attached) return this.refuse("err_stream_taken", 4409, "stream taken");
    const [client, server] = pair();
    this.ctx.acceptWebSocket(server, ["m", `m:${sid}`]);
    server.serializeAttachment({ role: "m", sid } satisfies Attachment);
    for (const f of att.pending ?? []) {
      const bytes = fromB64(f);
      server.send(bytes);
      this.relayed("bytes_phone_to_mac", bytes.byteLength);
    }
    phone.serializeAttachment({ ...att, attached: true, pending: [] } satisfies Attachment);
    this.count("streams_attached");
    return upgrade(client);
  }

  // MARK: Hibernation handlers

  async webSocketMessage(ws: WebSocket, msg: string | ArrayBuffer): Promise<void> {
    const att = ws.deserializeAttachment() as Attachment;
    const size = typeof msg === "string" ? msg.length : msg.byteLength;
    if (size > MAX_FRAME) {
      this.count("err_frame_too_large");
      return this.drop(ws, att, 1009, "frame too large");
    }
    if (att.role === "ctrl") {
      // Pings are answered by the auto-response and never get here; the only other frame is the Mac's goodbye.
      const why = parseAway(msg);
      if (!why) return;
      const away = { why, at: Date.now() } satisfies Away;
      await this.ctx.storage.put("away", away);
      this.drop(ws, att, 1000, "away");
      return this.closeStreams({ away });
    }
    const peer = this.ctx.getWebSockets(`${att.role === "p" ? "m" : "p"}:${att.sid}`)[0];
    if (peer) {
      peer.send(msg);
      if (att.role === "m") this.counts[frameSizeBucket(size)] = (this.counts[frameSizeBucket(size)] ?? 0) + 1;
      return this.relayed(att.role === "p" ? "bytes_phone_to_mac" : "bytes_mac_to_phone", size);
    }
    if (att.role === "m") return this.drop(ws, att, 1000, "phone gone");
    // Phone talking before the Mac joined: hold the frame (only the hello is expected here).
    const bytes = typeof msg === "string" ? new TextEncoder().encode(msg) : new Uint8Array(msg);
    const pending = [...(att.pending ?? []), toB64(bytes)];
    if (pending.join("").length > MAX_PENDING_BYTES) {
      this.count("err_mac_not_ready");
      return this.drop(ws, att, 1009, "mac not ready");
    }
    ws.serializeAttachment({ ...att, pending } satisfies Attachment);
  }

  async webSocketClose(ws: WebSocket, code: number, reason: string): Promise<void> {
    const att = ws.deserializeAttachment() as Attachment;
    this.drop(ws, att, code === 1005 || code === 1006 ? 1000 : code, reason);
    if (att.role === "ctrl") await this.macLeft(ws);
  }

  async webSocketError(ws: WebSocket): Promise<void> {
    this.count("err_socket_error");
    const att = ws.deserializeAttachment() as Attachment;
    this.drop(ws, att, 1011, "error");
    if (att.role === "ctrl") await this.macLeft(ws);
  }

  /**
   * The control socket closed: remember when, unless the Mac said why it left (or a newer socket took over), and
   * close the room's phone streams at once: nothing can serve them any more.
   */
  private async macLeft(ws: WebSocket) {
    if (this.ctx.getWebSockets("ctrl").some((w) => w !== ws && w.readyState === WebSocket.READY_STATE_OPEN)) return;
    const away = await this.ctx.storage.get<Away>("away");
    if (away) return this.closeStreams({ away });
    const lastSeen = Date.now();
    await this.ctx.storage.put("lastSeen", lastSeen);
    this.closeStreams({ lastSeen });
  }

  /** Closes every phone stream (4404 + the offline reason) and the Mac's data sockets. No storage, no wake-ups. */
  private closeStreams(presence: Presence) {
    for (const ws of this.ctx.getWebSockets("p")) {
      const att = ws.deserializeAttachment() as Attachment;
      if (!att.ended) this.count("streams_closed_mac_gone");
      this.endStream(ws, att);
      const { code, reason } = macGoneClose(presence, att.detailed === true);
      safeClose(ws, code, reason);
    }
    for (const ws of this.ctx.getWebSockets("m")) safeClose(ws, 1001, "mac gone");
  }

  /** Phone streams whose Mac never joined, and the metrics batch. */
  async alarm(): Promise<void> {
    const now = Date.now();
    let next = Infinity;
    for (const ws of this.ctx.getWebSockets("p")) {
      const att = ws.deserializeAttachment() as Attachment;
      if (att.attached) continue;
      const due = (att.opened ?? 0) + ATTACH_TIMEOUT_MS;
      if (due <= now) {
        this.count("err_attach_timeout");
        this.endStream(ws, att);
        safeClose(ws, 4408, "mac did not answer");
      } else next = Math.min(next, due);
    }
    await this.flushMetrics();
    if (this.flushAt) next = Math.min(next, this.flushAt); // the batch failed and is kept for a retry
    if (next !== Infinity) await this.ctx.storage.setAlarm(next);
  }

  // MARK: Metrics

  private count(c: Counter, n = 1) {
    this.counts[c] = (this.counts[c] ?? 0) + n;
    this.scheduleFlush();
  }

  private relayed(c: "bytes_phone_to_mac" | "bytes_mac_to_phone", bytes: number) {
    this.counts.frames_relayed = (this.counts.frames_relayed ?? 0) + 1;
    this.count(c, bytes);
  }

  private refuse(c: Counter, code: number, reason: string): Response {
    this.count(c);
    return closed(code, reason);
  }

  /** Counts a phone stream's end once, however many of its sockets report closing. */
  private endStream(phone: WebSocket, att: Attachment) {
    if (att.ended) return;
    try {
      phone.serializeAttachment({ ...att, ended: true } satisfies Attachment);
    } catch {
      // already closed; its close event won't come again
    }
    this.count("streams_closed");
  }

  /** At most one storage call per batch: the alarm is moved only when no flush is pending yet. */
  private scheduleFlush() {
    if (this.flushAt) return;
    this.flushAt = Date.now() + METRICS_FLUSH_MS;
    this.wakeAt(this.flushAt);
  }

  /** Sets the alarm to `at` unless it is already due sooner. */
  private wakeAt(at: number) {
    const storage = this.ctx.storage;
    storage.getAlarm()
      .then((cur) => (cur === null || at < cur ? storage.setAlarm(at) : undefined))
      .catch(() => {});
  }

  /**
   * Sends the batch, plus +1/-1 for the active-room gauge when this room's Mac came or went.
   * `macVersion` (the deployment the Mac was counted under) is kept in storage so the gauge
   * survives hibernation.
   */
  private async flushMetrics() {
    const counts = this.counts;
    this.counts = {};
    this.flushAt = 0;
    const version = versionId(this.env);
    const online = this.ctx.getWebSockets("ctrl").length > 0;
    const countedUnder = await this.ctx.storage.get<string>("macVersion");
    const macRooms: Record<string, number> = {};
    if (countedUnder && (!online || countedUnder !== version)) macRooms[countedUnder] = -1;
    if (online && countedUnder !== version) macRooms[version] = 1;
    if (!Object.keys(macRooms).length && !Object.keys(counts).length) return;
    try {
      await metricsStub(this.env).add({ version, counts, macRooms });
      if (online) await this.ctx.storage.put("macVersion", version);
      else if (countedUnder) await this.ctx.storage.delete("macVersion");
    } catch {
      for (const [k, n] of Object.entries(counts) as [Counter, number][]) this.counts[k] = (this.counts[k] ?? 0) + n;
      this.scheduleFlush();
    }
  }

  // MARK: Helpers

  /** Closes a socket and, for a stream, its other half. */
  private drop(ws: WebSocket, att: Attachment, code: number, reason: string) {
    if (att.role === "ctrl") {
      safeClose(ws, code, reason);
      return this.scheduleFlush(); // the Mac may have gone: update the active-room gauge
    }
    const peer = this.ctx.getWebSockets(`${att.role === "p" ? "m" : "p"}:${att.sid}`)[0];
    if (att.role === "p") this.endStream(ws, att);
    else if (peer) this.endStream(peer, peer.deserializeAttachment() as Attachment);
    safeClose(ws, code, reason);
    if (peer) safeClose(peer, code, reason);
  }

  /** Trust on first use: the first secret a Mac presents becomes its secret. */
  private async authorized(req: Request): Promise<boolean> {
    const m = /^Bearer (\S{32,})$/.exec(req.headers.get("Authorization") ?? "");
    if (!m) return false;
    const hash = await sha256(m[1]);
    const stored = await this.ctx.storage.get<string>("secretHash");
    if (!stored) {
      await this.ctx.storage.put("secretHash", hash);
      return true;
    }
    return timingSafeEqual(stored, hash);
  }
}

function pair(): [WebSocket, WebSocket] {
  const { 0: client, 1: server } = new WebSocketPair();
  return [client, server];
}

function upgrade(client: WebSocket): Response {
  return new Response(null, { status: 101, webSocket: client });
}

/** Accept then close at once, so the app sees a WebSocket close code rather than a bare HTTP error. */
function closed(code: number, reason: string): Response {
  const [client, server] = pair();
  server.accept();
  server.close(code, reason);
  return upgrade(client);
}

function safeClose(ws: WebSocket, code: number, reason: string) {
  try {
    ws.close(code, reason.slice(0, 120));
  } catch {
    // already closed
  }
}

function randomHex(bytes: number): string {
  return [...crypto.getRandomValues(new Uint8Array(bytes))].map((b) => b.toString(16).padStart(2, "0")).join("");
}

async function sha256(s: string): Promise<string> {
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s));
  return toB64(new Uint8Array(d));
}

function timingSafeEqual(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

function toB64(b: Uint8Array): string {
  let s = "";
  for (const x of b) s += String.fromCharCode(x);
  return btoa(s);
}

function fromB64(s: string): Uint8Array {
  return Uint8Array.from(atob(s), (c) => c.charCodeAt(0));
}
