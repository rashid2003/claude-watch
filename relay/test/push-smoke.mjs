// End-to-end check of /v1/push: starts a fake Apple and `wrangler dev` with a throwaway key, then sends pushes.
//   npm run smoke:push
// THEN="…": a command to run against it afterwards, with PUSH_RELAY_URL set (the Mac's RelayPushLiveTests).
import { spawn } from "node:child_process";
import { mkdtempSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";
import assert from "node:assert/strict";

const PORT = 8791, APPLE = 9797, base = `http://127.0.0.1:${PORT}`;
const pair = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]);
const pem = "-----BEGIN PRIVATE KEY-----\n" + Buffer.from(await crypto.subtle.exportKey("pkcs8", pair.privateKey)).toString("base64") + "\n-----END PRIVATE KEY-----";

const seen = [];
let answer = { status: 200, body: "" };
const apple = createServer((req, res) => {
  let body = "";
  req.on("data", (d) => (body += d)).on("end", () => {
    seen.push({ path: req.url, headers: req.headers, body: JSON.parse(body) });
    res.writeHead(answer.status).end(answer.body);
  });
}).listen(APPLE, "127.0.0.1");

const dir = mkdtempSync(join(tmpdir(), "relay-push-"));
const envFile = join(dir, "vars");
writeFileSync(envFile, `APNS_KEY="${pem.replaceAll("\n", "\\n")}"\nAPNS_ORIGIN="http://127.0.0.1:${APPLE}"\n`);
const dev = spawn("npx", ["wrangler", "dev", "--port", String(PORT), "--inspector-port", "0", "--ip", "127.0.0.1", "--env-file", envFile, "--persist-to", dir],
  { stdio: ["ignore", "pipe", "pipe"], detached: true, env: { ...process.env, WRANGLER_SEND_METRICS: "false" } });
let log = "";
dev.stdout.on("data", (d) => (log += d));
dev.stderr.on("data", (d) => (log += d));

const alphabet = "abcdefghijklmnopqrstuvwxyz234567";
const room = () => Array.from({ length: 26 }, () => alphabet[Math.floor(Math.random() * 32)]).join("");
const macId = room(), secret = "s".repeat(43), token = "ab".repeat(32), sealed = "QUJD".repeat(10);
const push = async (o, { auth = secret, id = macId } = {}) => {
  const r = await fetch(`${base}/v1/push/${id}`, { method: "POST", headers: { Authorization: `Bearer ${auth}` },
    body: JSON.stringify({ token, env: "sandbox", ...o }) });
  return { http: r.status, ...(await r.json()) };
};

try {
  const until = Date.now() + 40_000;
  while (!(await fetch(base + "/health").then((r) => r.ok, () => false))) {
    assert.ok(Date.now() < until, "wrangler dev didn't start\n" + log);
    await new Promise((r) => setTimeout(r, 300));
  }
  assert.deepEqual(await push({ type: "alert", kind: "prompt", sealed }), { http: 200, status: 200 });
  assert.equal(seen[0].path, `/3/device/${token}`);
  assert.equal(seen[0].body.aps.alert.body, "A chat needs you");
  assert.equal(seen[0].headers["apns-topic"], "dev.lajward.SessionWatch");
  assert.match(seen[0].headers.authorization, /^bearer [\w-]+\.[\w-]+\.[\w-]+$/);
  // Another Mac's room gets the same provider token.
  assert.equal((await push({ type: "background", sealed }, { id: room() })).status, 200);
  assert.equal(seen[1].headers.authorization, seen[0].headers.authorization);
  // Apple's refusal comes back as it is.
  answer = { status: 410, body: '{"reason":"Unregistered"}' };
  assert.deepEqual(await push({ type: "alert", kind: "chat" }), { http: 200, status: 410, reason: "Unregistered" });
  answer = { status: 200, body: "" };
  assert.equal((await push({ type: "alert", kind: "chat" }, { auth: "x".repeat(43) })).http, 401);
  assert.equal((await push({ type: "voip" })).http, 400);
  assert.equal((await push({ type: "alert", kind: "chat", pad: "x".repeat(9000) })).http, 413);
  assert.equal((await fetch(`${base}/v1/push/${macId}`)).status, 405);
  const many = await Promise.all(Array.from({ length: 200 }, () => push({ type: "background", sealed })));
  assert.ok(many.some((r) => r.http === 429), "rate limited");
  assert.ok(new Set(seen.map((s) => s.headers.authorization)).size === 1, "one provider token");
  if (process.env.THEN) {
    const n = seen.length;
    const child = spawn("sh", ["-c", process.env.THEN], { stdio: "inherit", env: { ...process.env, PUSH_RELAY_URL: base.replace("http", "ws") } });
    assert.equal(await new Promise((r) => child.on("exit", r)), 0, "THEN failed");
    assert.equal(seen.length - n, 5, "every push of the Mac's reached the fake Apple");
  }
  console.log(`ok: ${seen.length} pushes reached the fake Apple`);
} finally {
  process.kill(-dev.pid, "SIGTERM");
  apple.close();
}
