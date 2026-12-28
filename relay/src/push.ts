/**
 * Push for customers' iPhones: a Mac asks, the relay signs with our APNs key and hands it to Apple.
 *
 *   POST /v1/push/:macId   Authorization: Bearer <macSecret>   body: PushRequest
 *
 * The relay stays unable to read chats. What a notification says is sealed by the Mac with a key only its iPhone
 * has (`sealed`, ChaCha20-Poly1305); the words Apple and the relay see are the fixed ones below. A Mac can't choose
 * them, so nobody can use the endpoint to put their own text on a phone.
 */

export type PushType = "alert" | "background" | "liveactivity";

export interface ApnsRequest {
  host: string;
  path: string;
  headers: Record<string, string>;
  body: string;
}

/** What the notification says when the phone can't open the sealed part (an older app, or its key is gone). */
const TEXT: Record<string, string> = {
  prompt: "A chat needs you",
  chat: "A chat has news",
  account: "An account has news",
  system: "Your Mac needs a look",
  test: "Notifications work",
};

export const MAX_BODY = 8192;
const MAX_PAYLOAD = 4096; // Apple's limit
const TOKEN = /^[0-9a-f]{32,400}$/i;
const COLLAPSE = /^[A-Za-z0-9_-]{1,64}$/;
const SEALED = /^[A-Za-z0-9+/]{16,4000}={0,2}$/;
const APS_ACTIVITY = new Set([
  "timestamp", "event", "content-state", "stale-date", "dismissal-date", "attributes-type", "attributes",
  "input-push-token",
]);
const EVENTS = new Set(["start", "update", "end"]);

/** Checks a Mac's request and builds the one for Apple; a string is what is wrong with it. */
export function apnsRequest(raw: string, topic: string): ApnsRequest | string {
  let r: Record<string, unknown>;
  try {
    r = JSON.parse(raw);
  } catch {
    return "not json";
  }
  if (typeof r !== "object" || r === null || Array.isArray(r)) return "not an object";
  if (typeof r.token !== "string" || !TOKEN.test(r.token)) return "bad token";
  if (r.env !== "production" && r.env !== "sandbox") return "bad env";
  if (r.sealed !== undefined && (typeof r.sealed !== "string" || !SEALED.test(r.sealed))) return "bad sealed";
  if (r.collapse !== undefined && (typeof r.collapse !== "string" || !COLLAPSE.test(r.collapse))) return "bad collapse";

  const headers: Record<string, string> = { "apns-topic": topic, "apns-push-type": String(r.type) };
  let payload: Record<string, unknown>;
  switch (r.type) {
    case "alert": {
      const text = typeof r.kind === "string" && Object.hasOwn(TEXT, r.kind) ? TEXT[r.kind] : undefined;
      if (!text) return "bad kind";
      const aps: Record<string, unknown> = { alert: { title: "Session Watch", body: text }, sound: "default" };
      if (r.sealed) aps["mutable-content"] = 1; // the phone opens it before showing the notification
      payload = { aps };
      if (r.sealed) payload.sealed = r.sealed;
      headers["apns-priority"] = "10";
      if (r.collapse) headers["apns-collapse-id"] = r.collapse as string;
      break;
    }
    case "background":
      if (!r.sealed) return "bad sealed";
      payload = { aps: { "content-available": 1 }, sealed: r.sealed };
      headers["apns-priority"] = "5";
      break;
    case "liveactivity": {
      const a = r.aps as Record<string, unknown> | undefined;
      if (typeof a !== "object" || a === null || Array.isArray(a)) return "bad aps";
      if (!EVENTS.has(a.event as string)) return "bad event";
      if (Object.keys(a).some((k) => !APS_ACTIVITY.has(k))) return "bad aps key";
      const aps: Record<string, unknown> = { ...a };
      if (a.event === "start") aps.alert = { title: "Session Watch", body: "Tracking your accounts on the Lock Screen." };
      payload = { aps };
      headers["apns-topic"] = topic + ".push-type.liveactivity";
      headers["apns-priority"] = r.priority === 5 ? "5" : "10";
      break;
    }
    default:
      return "bad type";
  }
  const body = JSON.stringify(payload);
  if (new TextEncoder().encode(body).length > MAX_PAYLOAD) return "too large";
  const host = r.env === "sandbox" ? "api.sandbox.push.apple.com" : "api.push.apple.com";
  return { host, path: `/3/device/${r.token}`, headers, body };
}

/** Pushes one Mac may send in a minute, all its phones together. */
export const PUSHES_PER_MIN = 180;

/** Allows `max` hits in any 60 seconds. */
export class MinuteLimit {
  private hits: number[] = [];
  private readonly max: number;
  constructor(max: number) {
    this.max = max;
  }
  allow(now: number): boolean {
    this.hits = this.hits.filter((t) => now - t < 60_000);
    if (this.hits.length >= this.max) return false;
    this.hits.push(now);
    return true;
  }
}

// MARK: Apple's provider token

export interface SignedToken {
  token: string;
  at: number; // ms
  keyId: string;
}

const REFRESH_MS = 45 * 60_000; // Apple refuses tokens older than an hour
const MIN_AGE_MS = 20 * 60_000; // and complains when they are renewed more often than this

/** Whether to sign a new one. `rejected`: the token Apple just refused, if any. */
export function needsNewToken(cur: SignedToken | undefined, keyId: string, now: number, rejected?: string): boolean {
  if (!cur || cur.keyId !== keyId) return true;
  const age = now - cur.at;
  if (age >= REFRESH_MS || age < 0) return true;
  return rejected === cur.token && age >= MIN_AGE_MS;
}

/** An ES256 JWT for APNs from the .p8 file's text. */
export async function signProviderToken(pem: string, keyId: string, teamId: string, now: number): Promise<string> {
  const der = Uint8Array.from(atob(pem.replace(/-----[^-]+-----/g, "").replace(/\s+/g, "")), (c) => c.charCodeAt(0));
  const key = await crypto.subtle.importKey("pkcs8", der, { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const part = (o: object) => b64url(new TextEncoder().encode(JSON.stringify(o)));
  const input = `${part({ alg: "ES256", kid: keyId })}.${part({ iss: teamId, iat: Math.floor(now / 1000) })}`;
  const sig = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, new TextEncoder().encode(input));
  return `${input}.${b64url(new Uint8Array(sig))}`;
}

function b64url(b: Uint8Array): string {
  let s = "";
  for (const x of b) s += String.fromCharCode(x);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}
