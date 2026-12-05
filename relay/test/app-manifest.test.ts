// Unit test for GET /app/v1/manifest.json (src/app.ts) without wrangler:
//   npm run test:app        (node --experimental-strip-types --test, Node 22.6+)
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { appManifest } from "../src/app.ts";

const manifest = JSON.parse(readFileSync(new URL("../app/manifest.json", import.meta.url), "utf8"));
const url = "https://relay.swatch.lajward.dev/app/v1/manifest.json";

test("serves the manifest as cacheable JSON with an ETag", async () => {
  const r = await appManifest(new Request(url), manifest);
  assert.equal(r.status, 200);
  assert.match(r.headers.get("Content-Type") ?? "", /^application\/json/);
  assert.equal(r.headers.get("Cache-Control"), "public, max-age=300");
  assert.match(r.headers.get("ETag") ?? "", /^"[0-9a-f]{32}"$/);
  assert.deepEqual(await r.json(), manifest);
});

test("the shipped manifest has the fields the apps read", () => {
  assert.equal(manifest.schema, 1);
  for (const p of ["mac", "ios"]) assert.equal(typeof manifest.platforms[p], "object", p);
  assert.ok(Array.isArray(manifest.announcements));
  for (const a of manifest.announcements) {
    assert.equal(typeof a.id, "string");
    assert.equal(typeof a.title, "string");
  }
});

test("answers 304 to a matching If-None-Match, weak or in a list", async () => {
  const etag = (await appManifest(new Request(url), manifest)).headers.get("ETag")!;
  for (const h of [etag, `W/${etag}`, `"other", ${etag}`, "*"]) {
    const r = await appManifest(new Request(url, { headers: { "If-None-Match": h } }), manifest);
    assert.equal(r.status, 304, h);
    assert.equal(await r.text(), "");
    assert.equal(r.headers.get("ETag"), etag);
  }
  const stale = await appManifest(new Request(url, { headers: { "If-None-Match": '"old"' } }), manifest);
  assert.equal(stale.status, 200);
});

test("the ETag follows the content", async () => {
  const a = (await appManifest(new Request(url), { schema: 1 })).headers.get("ETag");
  const b = (await appManifest(new Request(url), { schema: 1, announcements: [] })).headers.get("ETag");
  assert.notEqual(a, b);
});

test("HEAD has no body; other methods are refused", async () => {
  const head = await appManifest(new Request(url, { method: "HEAD" }), manifest);
  assert.equal(head.status, 200);
  assert.equal(await head.text(), "");
  const post = await appManifest(new Request(url, { method: "POST", body: "{}" }), manifest);
  assert.equal(post.status, 405);
});
