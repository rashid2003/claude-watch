/* Buddy companion: the pure logic, with no DOM. Loaded by companion.js in the browser
   (window.CompanionCore) and by tests/website/companion-core.test.js in Node. */
(function (root, factory) {
  var api = factory();
  if (typeof module === "object" && module.exports) module.exports = api;
  else root.CompanionCore = api;
})(this, function () {
  "use strict";

  var CHARACTERS = ["blobby", "pixel", "bolt"];
  var NAMES = { blobby: "Blobby", pixel: "Pixel", bolt: "Bolt" };
  var BLURBS = {
    blobby: "The mint blob. Soft, loyal, a little dramatic.",
    pixel: "The retro critter. Eight bits, all heart.",
    bolt: "The little robot. Calm, precise, glows when it's thinking."
  };

  /* Each one is an event the app really shows, pointing at the section that explains it. */
  var NOTES = [
    { mood: "needsyou",    title: "tune the relay timeouts", reason: "Allow Bash: npx wrangler deploy?", target: "#prompts" },
    { mood: "celebrating", title: "ios pairing flow",        reason: "Finished",                         target: "#follow" },
    { mood: "needsyou",    title: "migrate d1 schema",       reason: "Plan ready for your review",       target: "#prompts" },
    { mood: "needsyou",    title: "draft the launch email",  reason: "Asks you a question",              target: "#prompts" },
    { mood: "error",       title: "swap at 6 GB",            reason: "Chrome is using 4.1 GB",           target: "#mac" },
    { mood: "celebrating", title: "refactor billing worker", reason: "Finished",                         target: "#follow" }
  ];

  function clamp(v, lo, hi) { return Math.min(hi, Math.max(lo, v)); }
  function lerp(a, b, t) { return a + (b - a) * t; }

  function pickCharacter(r) {
    return CHARACTERS[clamp(Math.floor(r * CHARACTERS.length), 0, CHARACTERS.length - 1)];
  }

  /* The character saved for this visit, or a random one when there is none (or it isn't one of ours). */
  function resolveCharacter(saved, r) {
    return CHARACTERS.indexOf(saved) >= 0 ? saved : pickCharacter(r);
  }

  /* The Buddy settings on the page default to on, as in the app; a saved "0" turns one off. */
  function prefOn(saved) { return saved !== "0"; }

  /* A random note index that is never `last` (pass -1 for "none yet"). */
  function nextNote(last, r) {
    var n = NOTES.length;
    if (last < 0 || last >= n) return clamp(Math.floor(r * n), 0, n - 1);
    var i = clamp(Math.floor(r * (n - 1)), 0, n - 2);
    return i >= last ? i + 1 : i;
  }

  function nextDelay(r) { return Math.round(12000 + clamp(r, 0, 1) * 8000); }

  /* The app's busy walk (BuddyPet.step): a sine around home, facing the way it moves. */
  function wander(phase, reach) {
    return { offset: Math.sin(phase) * reach, facingLeft: Math.cos(phase) < 0 };
  }

  function reachFor(homeX, minX, maxX) {
    return Math.min(150, Math.max(0, Math.min(homeX - minX, maxX - homeX)));
  }

  /* mode: "out" | "walking" | "seated"; ratio: how much of the stage is visible. */
  function seatAction(mode, ratio) {
    if (mode === "out" && ratio >= 0.5) return "arrive";
    if (mode === "seated" && ratio < 0.15) return "leave";
    return null;
  }

  function walkDuration(distance) { return Math.round(clamp(Math.abs(distance) / 0.35, 500, 2600)); }

  function isFastScroll(pxPerMs) { return pxPerMs > 2.5; }

  return {
    CHARACTERS: CHARACTERS, NAMES: NAMES, BLURBS: BLURBS, NOTES: NOTES,
    clamp: clamp, lerp: lerp, pickCharacter: pickCharacter, resolveCharacter: resolveCharacter, prefOn: prefOn,
    nextNote: nextNote, nextDelay: nextDelay,
    wander: wander, reachFor: reachFor, seatAction: seatAction, walkDuration: walkDuration,
    isFastScroll: isFastScroll
  };
});
