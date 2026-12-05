"use strict";
// buddy.js plays sprite sheets rendered from the app by scripts/render-buddy/render.sh.
// Its table, frames.json and the files themselves must agree.
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const dir = path.join(__dirname, "../../website/assets");
const frames = JSON.parse(fs.readFileSync(path.join(dir, "buddy/frames.json"), "utf8"));

function loadBuddy() {
  const ctx = { window: {}, document: { currentScript: null, createElement: () => ({}), head: { appendChild() {} } } };
  vm.runInNewContext(fs.readFileSync(path.join(dir, "buddy.js"), "utf8"), ctx);
  return ctx.window.Buddy;
}

/* Width and height of a lossless (VP8L) WebP, from its header. */
function webpSize(buf) {
  assert.equal(buf.toString("ascii", 0, 4), "RIFF");
  assert.equal(buf.toString("ascii", 8, 12), "WEBP");
  assert.equal(buf.toString("ascii", 12, 16), "VP8L", "sheets are lossless WebP");
  const b = buf.readUInt32LE(21);
  return { w: (b & 0x3fff) + 1, h: ((b >> 14) & 0x3fff) + 1 };
}

test("a sheet for every character and mood", () => {
  const B = loadBuddy();
  for (const c of ["blobby", "pixel", "bolt"]) {
    for (const m of Object.keys(B.MOODS)) assert.ok(frames[`${c}-${m}`], `${c}-${m} in frames.json`);
  }
  assert.deepEqual(Object.keys(B.MOODS).sort(), ["busy", "celebrating", "error", "needsyou", "sleeping"]);
});

test("buddy.js plays what frames.json describes", () => {
  const B = loadBuddy();
  assert.deepEqual(Object.keys(B.SHEETS).sort(), Object.keys(frames).sort());
  for (const [k, f] of Object.entries(frames)) {
    assert.equal(B.SHEETS[k][0], f.frames, k);
    assert.ok(Math.abs(B.SHEETS[k][1] - f.seconds) < 1e-3, k);
    assert.ok(f.fps > 12 && f.fps < 30, `${k} plays at ${f.fps} fps`);
  }
});

test("each file is one horizontal strip of its frames", () => {
  for (const [k, f] of Object.entries(frames)) {
    const { w, h } = webpSize(fs.readFileSync(path.join(dir, "buddy", `${k}.webp`)));
    assert.equal(h, f.size, k);
    assert.equal(w, f.size * f.frames, k);
  }
});
