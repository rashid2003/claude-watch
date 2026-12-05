// Unit test for the offline close reason (src/presence.ts):  npm run test:presence
import { test } from "node:test";
import assert from "node:assert/strict";
import { macGoneClose, offlineReason, parseAway } from "../src/presence.ts";
import { FRAME_SIZE_COUNTERS, frameSizeBucket } from "../src/sizes.ts";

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

test("a Mac that leaves closes its phone streams with the offline reason", () => {
  // The control socket closed without a goodbye: phones hear "gone" at once, like a new connect would.
  assert.deepEqual(macGoneClose({ lastSeen: 1_796_512_380_000 }, true), { code: 4404, reason: "mac offline;since=1796512380;why=gone" });
  // It said it was going to sleep.
  assert.deepEqual(macGoneClose({ away: { why: "sleep", at: 1_796_512_380_000 } }, true), { code: 4404, reason: "mac offline;since=1796512380;why=sleep" });
  // Older phones match the bare reason exactly.
  assert.deepEqual(macGoneClose({ lastSeen: 1_796_512_380_000 }, false), { code: 4404, reason: "mac offline" });
});

test("Mac → phone frame sizes land in one bucket each", () => {
  assert.equal(frameSizeBucket(20), "mac_to_phone_le_256");     // hb
  assert.equal(frameSizeBucket(256), "mac_to_phone_le_256");
  assert.equal(frameSizeBucket(257), "mac_to_phone_le_1k");     // a prompt
  assert.equal(frameSizeBucket(6_400), "mac_to_phone_le_16k");  // a compressed snapshot
  assert.equal(frameSizeBucket(38_565), "mac_to_phone_le_64k"); // an old Mac's whole snapshot
  assert.equal(frameSizeBucket(1 << 20), "mac_to_phone_gt_64k");
  assert.equal(new Set(FRAME_SIZE_COUNTERS).size, FRAME_SIZE_COUNTERS.length);
});
