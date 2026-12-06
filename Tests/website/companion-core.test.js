"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const C = require("../../website/assets/companion-core.js");

test("pickCharacter maps [0,1) onto the three characters", () => {
  assert.equal(C.pickCharacter(0), "blobby");
  assert.equal(C.pickCharacter(0.34), "pixel");
  assert.equal(C.pickCharacter(0.67), "bolt");
  assert.equal(C.pickCharacter(0.999999), "bolt");
  assert.equal(C.pickCharacter(1), "bolt"); // defensive: never out of range
});

test("resolveCharacter keeps a saved character and picks one otherwise", () => {
  assert.equal(C.resolveCharacter("bolt", 0), "bolt");
  assert.equal(C.resolveCharacter("pixel", 0.99), "pixel");
  assert.equal(C.resolveCharacter(null, 0), "blobby");
  assert.equal(C.resolveCharacter("robot", 0.99), "bolt");
  assert.equal(C.resolveCharacter("", 0.5), "pixel");
});

test("every character has a name and a one-line blurb", () => {
  C.CHARACTERS.forEach((c) => {
    assert.ok(C.NAMES[c]);
    assert.match(C.BLURBS[c], /^[A-Z].*\.$/);
  });
});

test("prefOn: settings are on unless saved as \"0\"", () => {
  assert.equal(C.prefOn(null), true);
  assert.equal(C.prefOn("1"), true);
  assert.equal(C.prefOn("0"), false);
});

test("every note has a mood, title, reason and an in-page target", () => {
  assert.ok(C.NOTES.length >= 6);
  C.NOTES.forEach((n) => {
    assert.ok(["needsyou", "celebrating", "error"].includes(n.mood), n.title);
    assert.ok(n.title && n.reason);
    assert.match(n.target, /^#[a-z-]+$/);
  });
});

test("nextNote never repeats the previous note", () => {
  for (let last = 0; last < C.NOTES.length; last++) {
    for (let r = 0; r < 1; r += 0.01) {
      const i = C.nextNote(last, r);
      assert.notEqual(i, last);
      assert.ok(i >= 0 && i < C.NOTES.length);
    }
  }
});

test("nextNote with no previous note can pick any note", () => {
  assert.equal(C.nextNote(-1, 0), 0);
  assert.equal(C.nextNote(-1, 0.9999), C.NOTES.length - 1);
});

test("nextDelay is between 12 and 20 seconds", () => {
  assert.equal(C.nextDelay(0), 12000);
  assert.equal(C.nextDelay(0.5), 16000);
  assert.ok(C.nextDelay(0.9999) <= 20000);
});

test("wander follows a sine and faces its direction of travel", () => {
  const a = C.wander(0, 100);
  assert.equal(a.offset, 0);
  assert.equal(a.facingLeft, false); // cos(0) > 0: moving right
  const b = C.wander(Math.PI, 100);
  assert.ok(Math.abs(b.offset) < 1e-9);
  assert.equal(b.facingLeft, true); // cos(pi) < 0: moving left
  assert.ok(Math.abs(C.wander(Math.PI / 2, 100).offset - 100) < 1e-9);
});

test("reachFor is capped at 150px and by the room on each side", () => {
  assert.equal(C.reachFor(500, 0, 2000), 150);
  assert.equal(C.reachFor(40, 0, 2000), 40);
  assert.equal(C.reachFor(1950, 0, 2000), 50);
  assert.equal(C.reachFor(-10, 0, 2000), 0);
});

test("seatAction arrives at 50% visible and leaves under 15%", () => {
  assert.equal(C.seatAction("out", 0.49), null);
  assert.equal(C.seatAction("out", 0.5), "arrive");
  assert.equal(C.seatAction("seated", 0.3), null);
  assert.equal(C.seatAction("seated", 0.14), "leave");
  assert.equal(C.seatAction("walking", 0.9), null);
  assert.equal(C.seatAction("walking", 0), null);
});

test("walkDuration walks ~350 px/s, clamped to 0.5–2.6 s", () => {
  assert.equal(C.walkDuration(0), 500);
  assert.equal(C.walkDuration(350), 1000);
  assert.equal(C.walkDuration(-350), 1000);
  assert.equal(C.walkDuration(5000), 2600);
});

test("isFastScroll is true above 2.5 px/ms", () => {
  assert.equal(C.isFastScroll(1), false);
  assert.equal(C.isFastScroll(2.5), false);
  assert.equal(C.isFastScroll(3), true);
});

test("clamp and lerp", () => {
  assert.equal(C.clamp(5, 0, 3), 3);
  assert.equal(C.clamp(-1, 0, 3), 0);
  assert.equal(C.lerp(0, 10, 0.25), 2.5);
});
