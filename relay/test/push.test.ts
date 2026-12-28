// Unit test for push requests and Apple's provider token (src/push.ts):  npm run test:push
import { test } from "node:test";
import assert from "node:assert/strict";
import { apnsRequest, MinuteLimit, needsNewToken, signProviderToken, type ApnsRequest } from "../src/push.ts";

const token = "ab".repeat(32), sealed = "QUJD".repeat(20), topic = "dev.x";
const build = (o: object) => apnsRequest(JSON.stringify({ token, env: "production", ...o }), topic);
const ok = (o: object): ApnsRequest => {
  const r = build(o);
  assert.ok(typeof r === "object", String(r));
  return r;
};

test("an alert shows only the relay's own words; the rest is sealed", () => {
  const r = ok({ type: "alert", kind: "prompt", sealed, collapse: "c1", title: "my text", alert: { body: "my text" } });
  assert.equal(r.host, "api.push.apple.com");
  assert.equal(r.path, `/3/device/${token}`);
  assert.deepEqual(JSON.parse(r.body), {
    aps: { alert: { title: "Session Watch", body: "A chat needs you" }, sound: "default", "mutable-content": 1 }, sealed,
  });
  assert.deepEqual(r.headers, { "apns-topic": topic, "apns-push-type": "alert", "apns-priority": "10", "apns-collapse-id": "c1" });
  assert.equal(ok({ env: "sandbox", type: "alert", kind: "chat" }).host, "api.sandbox.push.apple.com");
  assert.equal(JSON.parse(ok({ type: "alert", kind: "chat" }).body).aps["mutable-content"], undefined);
});

test("a background push is silent and sealed", () => {
  const r = ok({ type: "background", sealed });
  assert.deepEqual(JSON.parse(r.body), { aps: { "content-available": 1 }, sealed });
  assert.equal(r.headers["apns-priority"], "5");
  assert.equal(build({ type: "background" }), "bad sealed");
});

test("a Live Activity push keeps its aps; a start gets the relay's alert", () => {
  const aps = { timestamp: 1, event: "update", "content-state": { sealed }, "stale-date": 2 };
  const r = ok({ type: "liveactivity", priority: 5, aps });
  assert.deepEqual(JSON.parse(r.body), { aps });
  assert.equal(r.headers["apns-topic"], "dev.x.push-type.liveactivity");
  assert.equal(r.headers["apns-priority"], "5");
  assert.equal(JSON.parse(ok({ type: "liveactivity", aps: { event: "start" } }).body).aps.alert.title, "Session Watch");
  assert.equal(build({ type: "liveactivity", aps: { event: "update", alert: { body: "spam" } } }), "bad aps key");
  assert.equal(build({ type: "liveactivity", aps: { event: "zap" } }), "bad event");
});

test("refuses what isn't a push", () => {
  assert.equal(apnsRequest("{", topic), "not json");
  assert.equal(apnsRequest("null", topic), "not an object");
  assert.equal(build({ token: "../../x", type: "alert", kind: "chat" }), "bad token");
  assert.equal(build({ env: "evil.com", type: "alert", kind: "chat" }), "bad env");
  assert.equal(build({ type: "voip" }), "bad type");
  assert.equal(build({ type: "alert", kind: "toString" }), "bad kind");
  assert.equal(build({ type: "alert", kind: "chat", collapse: "a\r\nb" }), "bad collapse");
  assert.equal(build({ type: "liveactivity", aps: { event: "update", "content-state": "x".repeat(4096) } }), "too large");
});

test("limits pushes a minute", () => {
  const l = new MinuteLimit(2);
  assert.deepEqual([l.allow(0), l.allow(1), l.allow(2), l.allow(60_001)], [true, true, false, true]);
});

test("one provider token for 45 minutes, renewed early only when refused and old enough", () => {
  const min = 60_000, cur = { token: "t", at: 0, keyId: "K" };
  assert.equal(needsNewToken(undefined, "K", 0), true);
  assert.equal(needsNewToken(cur, "K", 44 * min), false);
  assert.equal(needsNewToken(cur, "K", 45 * min), true);
  assert.equal(needsNewToken(cur, "NEW", min), true);
  assert.equal(needsNewToken(cur, "K", 5 * min, "t"), false);
  assert.equal(needsNewToken(cur, "K", 21 * min, "t"), true);
  assert.equal(needsNewToken(cur, "K", 21 * min, "older"), false);
});

test("signs an ES256 token from a .p8", async () => {
  const pair = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]);
  const der = Buffer.from(await crypto.subtle.exportKey("pkcs8", pair.privateKey)).toString("base64");
  const pem = `-----BEGIN PRIVATE KEY-----\n${der.match(/.{1,64}/g)!.join("\n")}\n-----END PRIVATE KEY-----`;
  const [h, c, s] = (await signProviderToken(pem, "KEY", "TEAM", 1_790_600_000_999)).split(".");
  assert.deepEqual(JSON.parse(Buffer.from(h, "base64url").toString()), { alg: "ES256", kid: "KEY" });
  assert.deepEqual(JSON.parse(Buffer.from(c, "base64url").toString()), { iss: "TEAM", iat: 1_790_600_000 });
  assert.ok(await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, pair.publicKey, Buffer.from(s, "base64url"), Buffer.from(`${h}.${c}`)));
});
