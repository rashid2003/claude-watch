"use strict";
// The landing hero: the real overview window and a card showing the moment its limited account
// (Acme) resets. The card's chats are the ones the screenshot shows stopped on Acme.
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

const html = fs.readFileSync(path.join(__dirname, "../../website/index.html"), "utf8");
const hero = html.slice(html.indexOf('<header class="hero">'), html.indexOf("</header>"));

test("the hero has no avatar arc and no gradient headline", () => {
  assert.ok(hero.length > 0, "hero found");
  assert.doesNotMatch(hero, /class="crew/);
  assert.doesNotMatch(hero, /class="grad"/);
  assert.match(hero, /<h1[^>]*>Every coding agent\.(<br>)?\s*Every account\.(<br>)?\s*Back the moment the cap&nbsp;<em>resets\.<\/em><\/h1>/);
});

test("two CTAs: download first, then how it works", () => {
  const ctas = hero.match(/<div class="ctas[^"]*">([\s\S]*?)<\/div>/)[1];
  const hrefs = [...ctas.matchAll(/href="([^"]+)"/g)].map((m) => m[1]);
  assert.deepEqual(hrefs, ["download.html", "#limits"]);
  assert.match(ctas, /Download for Mac/);
});

test("future agents are only ever 'Coming soon'", () => {
  const agents = [...hero.matchAll(/<li class="agent (live|soon)">(?:<span[^>]*><\/span>)?([^<]+)<em>([^<]+)<\/em>/g)].map((m) => [m[1], m[2], m[3]]);
  assert.deepEqual(agents, [
    ["live", "Claude Code + desktop app", "Supported"],
    ["soon", "Codex", "Coming soon"],
    ["soon", "Gemini CLI", "Coming soon"],
    ["soon", "Cursor", "Coming soon"]
  ]);
});

test("the reset card shows Acme's three stopped chats, in its final (resumed) state", () => {
  const card = hero.slice(hero.indexOf('id="reset-card"'));
  assert.match(card, /^id="reset-card"[^>]*role="img"[^>]*aria-label="[^"]{40,}"/);
  assert.match(hero, /class="reset-card is-reset is-back"/);
  const rows = [...card.matchAll(/<li class="done"><b>([^<]+)<\/b>/g)].map((m) => m[1]);
  assert.deepEqual(rows, ["Refactor the billing worker", "Migrate the D1 schema", "Fix flaky invoice tests"]);
  const alt = hero.match(/mac-overview-dark\.png"[^>]*alt="([^"]+)"/)[1];
  assert.match(alt, /Acme is limited until 4:00 AM, with three chats that hit the limit/);
  assert.match(card, /<span class="rc-time">4:00:00<\/span>/);
  // One small real Buddy, the visitor's own character: no extra sprite sheets.
  assert.deepEqual([...hero.matchAll(/data-buddy="([a-z]+)"/g)].map((m) => m[1]), ["current"]);
});
