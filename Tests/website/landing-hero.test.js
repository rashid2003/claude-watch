"use strict";
// The landing hero: the real Chats window and a card with the permission prompt its "needs you"
// chat (Tune the relay timeouts, on Labs) is waiting on, as the iPhone app shows it.
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

const html = fs.readFileSync(path.join(__dirname, "../../website/index.html"), "utf8");
const hero = html.slice(html.indexOf('<header class="hero">'), html.indexOf("</header>"));

test("the hero leads with the iPhone, no gradient headline", () => {
  assert.ok(hero.length > 0, "hero found");
  assert.doesNotMatch(hero, /class="crew/);
  assert.doesNotMatch(hero, /class="grad"/);
  assert.match(hero, /<h1[^>]*>Follow and steer your coding agent from your&nbsp;<em>iPhone\.<\/em><\/h1>/);
});

test("two CTAs: download first, then how it works", () => {
  const ctas = hero.match(/<div class="ctas[^"]*">([\s\S]*?)<\/div>/)[1];
  const hrefs = [...ctas.matchAll(/href="([^"]+)"/g)].map((m) => m[1]);
  assert.deepEqual(hrefs, ["download.html", "#follow"]);
  assert.match(ctas, /Download for Mac/);
});

test("future agents are only ever 'Planned'", () => {
  const agents = [...hero.matchAll(/<li class="agent (live|soon)">(?:<span[^>]*><\/span>)?([^<]+)<em>([^<]+)<\/em>/g)].map((m) => [m[1], m[2], m[3]]);
  assert.deepEqual(agents, [
    ["live", "Claude Code + desktop app", "Supported"],
    ["soon", "Codex", "Planned"],
    ["soon", "Gemini CLI", "Planned"]
  ]);
});

test("the prompt card is the shot's needs-you chat and its real command", () => {
  const card = hero.slice(hero.indexOf('id="prompt-card"'));
  assert.match(card, /^id="prompt-card"[^>]*role="img"[^>]*aria-label="[^"]{40,}"/);
  assert.match(hero, /class="prompt-card"/);
  assert.match(card, /<b>Tune the relay timeouts<\/b><span>Labs · relay<\/span>/);
  assert.match(card, /<code class="pc-cmd">npx wrangler deploy --env staging<\/code>/);
  const alt = hero.match(/mac-chats\.png"[^>]*alt="([^"]+)"/)[1];
  assert.match(alt, /Tune the relay timeouts, on Labs, needs you/);
  // One small real Buddy, the visitor's own character: no extra sprite sheets.
  assert.deepEqual([...hero.matchAll(/data-buddy="([a-z]+)"/g)].map((m) => m[1]), ["current"]);
});

test("nothing about caps, resets, accounts or prices on the landing page", () => {
  const text = html.replace(/<[^>]+>/g, " ");
  assert.doesNotMatch(text, /every account|cap resets?|back the moment|retry queue|auto-?resume|auto-?resend|\$\d/i);
  assert.doesNotMatch(html, /pricing\.html|billing\.js|data-price=|data-checkout=/);
});
