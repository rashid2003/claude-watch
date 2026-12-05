// Unit test for the offline close reason (src/presence.ts):  npm run test:presence
import { test } from "node:test";
import assert from "node:assert/strict";
import { offlineReason, parseAway } from "../src/presence.ts";

test("reads the Mac's away frame", () => {
  assert.equal(parseAway('{"t":"away","why":"sleep"}'), "sleep");
  assert.equal(parseAway('{"why":"sleep","t":"away"}'), "sleep");
  assert.equal(parseAway('{"t":"away","why":"Sleep; drop table"}'), "away");
  assert.equal(parseAway('{"t":"away"}'), "away");
  assert.equal(parseAway('{"t":"ping"}'), null);
  assert.equal(parseAway("not json"), null);
  assert.equal(parseAway(new ArrayBuffer(4)), null);
});

test("older phones keep the bare reason", () => {
  assert.equal(offlineReason({ away: { why: "sleep", at: 1_796_512_380_000 } }, false), "mac offline");
});

test("asleep, gone, never seen", () => {
  assert.equal(offlineReason({ away: { why: "sleep", at: 1_796_512_380_123 } }, true), "mac offline;since=1796512380;why=sleep");
  assert.equal(offlineReason({ lastSeen: 1_796_512_380_000 }, true), "mac offline;since=1796512380;why=gone");
  assert.equal(offlineReason({ away: { why: "sleep", at: 2_000 }, lastSeen: 9_000 }, true), "mac offline;since=2;why=sleep");
  assert.equal(offlineReason({}, true), "mac offline");
});

test("fits a WebSocket close reason", () => {
  const r = offlineReason({ away: { why: "abcdefghijklmnop", at: 99_999_999_999_999 } }, true);
  assert.ok(new TextEncoder().encode(r).length <= 123, r);
});
