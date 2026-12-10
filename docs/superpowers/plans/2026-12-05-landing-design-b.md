# Website redesign B with walking Buddy: implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task by task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Rebuild the 9-page Session Watch site in the "Mac product page" look (mockup B). Position it around coding agents, and add a Buddy companion that walks around the landing page and sits in its seat in the Buddy section.

**Architecture:**
- Static site, no build step.
- One shared stylesheet, `website/assets/site.css`, rewritten from mockup B.
- `index.html` is rebuilt from the mockup; the other 8 pages keep their content and get the new nav, footer and styles.
- Buddy logic is split in two:
  - a pure, unit-tested core: `companion-core.js`
  - a DOM layer: `companion.js`, built on the existing `buddy.js` art

**Tech stack:** HTML, CSS, vanilla JS (ES5 style, like the existing assets), `node --test` (Node 22) for the core, headless Chrome for screenshots.

**Spec:** `docs/superpowers/specs/2026-12-05-landing-design-b.md`. **Branch:** `feat/website-design-b`.

---

## File map

| File | Responsibility |
|---|---|
| `docs/superpowers/specs/assets/landing-b-mockup.html` | Create (copy). The approved mockup, the source of the markup and CSS. |
| `website/assets/companion-core.js` | Create. Pure logic: character pick, notification rotation, wander maths, seat state machine, walk timing. UMD: `window.CompanionCore` in the browser, `module.exports` in Node. |
| `tests/website/companion-core.test.js` | Create. `node --test` unit tests for the core. |
| `website/assets/buddy.js` | Modify. Add a flip group, plus `setFacing`, `setPose` and `look`, and the walk/sit/wave pose CSS. |
| `tests/website/buddy-poses.html` | Create. Dev-only page showing every character × pose × mood, for screenshots. Outside `website/` so it never deploys. |
| `website/assets/site.css` | Rewrite. Mockup B CSS, legacy page components restyled, and the agent row, seats and companion. |
| `website/assets/landing.js` | Create. Nav scroll state and the reveal-on-scroll (hero revealed immediately). |
| `website/assets/companion.js` | Create. The companion on screen (wander, bubbles, drag, hide) and the walk to and from the seat. |
| `website/index.html` | Rewrite from the mockup, with agent-first copy, the agent row, the Buddy seats and the FAQ entry. |
| `website/{pricing,download,docs,changelog,support,privacy,terms,thanks}.html` | Modify. New nav and footer, Google Fonts removed, chrome text in sentence case. |
| `scripts/site-check.sh` | Create. Static checks, unit tests and screenshots. |
| `website/README.md` | Modify. The design section describes B and Buddy. |

Mockup path used below: `M=docs/superpowers/specs/assets/landing-b-mockup.html` (after Task 1).

---

### Task 1: Commit the mockup as a reference

**Files:**
- Create: `docs/superpowers/specs/assets/landing-b-mockup.html`

- [ ] **Step 1: Copy the mockup**

```bash
mkdir -p docs/superpowers/specs/assets
cp .superpowers/brainstorm/69716-1796421976/content/landing-b.html docs/superpowers/specs/assets/landing-b-mockup.html
```

- [ ] **Step 2: Commit**

```bash
git add docs/superpowers/specs/assets/landing-b-mockup.html
git commit -m "Keep the approved landing mockup next to its spec"
```

---

### Task 2: Companion core logic (TDD)

**Files:**
- Create: `website/assets/companion-core.js`
- Test: `tests/website/companion-core.test.js`

- [ ] **Step 1: Write the failing tests**

`tests/website/companion-core.test.js`:

```js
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
```

- [ ] **Step 2: Run them and check they fail**

Run: `node --test tests/website/`
Expected: FAIL with `Cannot find module '../../website/assets/companion-core.js'`.

- [ ] **Step 3: Implement**

`website/assets/companion-core.js`:

```js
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

  /* Each one is an event the app really shows, pointing at the section that explains it. */
  var NOTES = [
    { mood: "needsyou",    title: "acme",                    reason: "5-hour cap in ~30 min",          target: "#forecast" },
    { mood: "celebrating", title: "Acme is free again",      reason: "resuming 3 chats",               target: "#resume" },
    { mood: "error",       title: "ios pairing flow",        reason: "limit hit again, back in queue", target: "#resume" },
    { mood: "needsyou",    title: "migrate d1 schema",       reason: "Allow Bash: npm test?",          target: "#phone" },
    { mood: "error",       title: "swap at 6 GB",            reason: "Chrome is using 4.1 GB",         target: "#mac" },
    { mood: "celebrating", title: "refactor billing worker", reason: "Finished, verified",             target: "#resume" }
  ];

  function clamp(v, lo, hi) { return Math.min(hi, Math.max(lo, v)); }
  function lerp(a, b, t) { return a + (b - a) * t; }

  function pickCharacter(r) {
    return CHARACTERS[clamp(Math.floor(r * CHARACTERS.length), 0, CHARACTERS.length - 1)];
  }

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

  /* mode: "out" | "walking" | "seated"; ratio: how much of the seats row is visible. */
  function seatAction(mode, ratio) {
    if (mode === "out" && ratio >= 0.5) return "arrive";
    if (mode === "seated" && ratio < 0.15) return "leave";
    return null;
  }

  function walkDuration(distance) { return Math.round(clamp(Math.abs(distance) / 0.35, 500, 2600)); }

  function isFastScroll(pxPerMs) { return pxPerMs > 2.5; }

  return {
    CHARACTERS: CHARACTERS, NAMES: NAMES, NOTES: NOTES,
    clamp: clamp, lerp: lerp, pickCharacter: pickCharacter, nextNote: nextNote, nextDelay: nextDelay,
    wander: wander, reachFor: reachFor, seatAction: seatAction, walkDuration: walkDuration,
    isFastScroll: isFastScroll
  };
});
```

- [ ] **Step 4: Run the tests and check they pass**

Run: `node --test tests/website/`
Expected: `# pass 11`, `# fail 0`.

- [ ] **Step 5: Commit**

```bash
git add website/assets/companion-core.js tests/website/companion-core.test.js
git commit -m "Add the Buddy companion's core logic, with tests"
```

---

### Task 3: Teach Buddy to face, walk, sit, wave and look

**Files:**
- Modify: `website/assets/buddy.js` (`build()` around line 202, `window.Buddy` around line 213, the CSS array at the end)
- Create: `tests/website/buddy-poses.html`

- [ ] **Step 1: Write the visual check page (it fails until the API exists)**

`tests/website/buddy-poses.html`:

```html
<!doctype html>
<html lang="en"><head><meta charset="utf-8"><title>buddy poses</title>
<style>
  body{margin:0;background:#0d0c10;color:#f5f3f0;font:13px -apple-system,system-ui,sans-serif;padding:20px}
  .row{display:flex;gap:18px;align-items:end;margin-bottom:18px}
  .cell{width:110px;text-align:center}.h{width:110px;height:110px}
  #err{color:#e66666;font-weight:700}
</style></head><body>
<div id="err"></div><div id="grid"></div>
<script src="../../website/assets/buddy.js"></script>
<script>
  var grid = document.getElementById("grid");
  try {
    ["blobby", "pixel", "bolt"].forEach(function (c) {
      var row = document.createElement("div"); row.className = "row";
      [["busy", null, false], ["busy", null, true], ["busy", "walk", false], ["busy", "sit", false],
       ["celebrating", "wave", false], ["needsyou", null, false], ["sleeping", null, false], ["error", null, false]]
      .forEach(function (s) {
        var cell = document.createElement("div"); cell.className = "cell";
        var h = document.createElement("div"); h.className = "h"; cell.appendChild(h);
        cell.appendChild(document.createTextNode(c + " " + s[0] + (s[1] ? " " + s[1] : "") + (s[2] ? " left" : "")));
        row.appendChild(cell);
        Buddy.mount(h, c, s[0]);
        Buddy.setFacing(h, s[2]);
        Buddy.setPose(h, s[1]);
        Buddy.look(h, s[2] ? -1 : 1, 0.5);
      });
      grid.appendChild(row);
    });
  } catch (e) { document.getElementById("err").textContent = "ERROR: " + e.message; }
</script></body></html>
```

- [ ] **Step 2: Render it and check that it fails**

```bash
CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
"$CHROME" --headless=new --disable-gpu --dump-dom "file://$PWD/tests/website/buddy-poses.html" 2>/dev/null | grep -o 'ERROR: [^<]*'
```
Expected: `ERROR: Buddy.setFacing is not a function`

- [ ] **Step 3: Add the flip group in `build()`**

In `build(charName)`, replace

```js
    mover.appendChild(faces(charName));
    svg.appendChild(mover);
```

with

```js
    mover.appendChild(faces(charName));
    var flip = el("g", { class: "b-flip" });   // mirrored by setFacing; props stay unmirrored
    flip.appendChild(mover);
    svg.appendChild(flip);
```

- [ ] **Step 4: Add the API**

In `window.Buddy`, after `setMood: function (host, mood) { ... }`, add (keep the comma after `setMood`'s closing brace):

```js
    /* Mirror the body to face left (true) or right (false). */
    setFacing: function (host, left) {
      var f = host.querySelector(".b-flip");
      if (!f) return;
      if (left) f.setAttribute("transform", "translate(100 0) scale(-1 1)");
      else f.removeAttribute("transform");
    },
    /* "walk" | "sit" | "wave" | null. A pose overrides the mood's body motion, not its face. */
    setPose: function (host, pose) {
      var svg = host.querySelector("svg");
      if (!svg) return;
      ["walk", "sit", "wave"].forEach(function (p) { svg.classList.remove("pose-" + p); });
      if (pose) svg.classList.add("pose-" + pose);
    },
    /* Eyes and mouth follow a point: x, y in [-1, 1] (body space, before mirroring). */
    look: function (host, x, y) {
      var f = host.querySelector(".b-face");
      if (!f) return;
      x = Math.max(-1, Math.min(1, x || 0)); y = Math.max(-1, Math.min(1, y || 0));
      f.setAttribute("transform", "translate(" + (x * 2.5).toFixed(2) + " " + (y * 1.5).toFixed(2) + ")");
    }
```

- [ ] **Step 5: Add the pose CSS**

In the `css` array, insert before the `@media (prefers-reduced-motion...` line:

```js
    ".pose-walk .b-move{animation:bd-waddle .42s ease-in-out infinite !important}",
    ".pose-sit .b-move{animation:bd-sit .5s ease-out both !important}",
    ".pose-wave .b-move{animation:bd-hop .5s ease-in-out 2 !important}",
    ".pose-wave .b-arm-r{animation:bd-wave .5s ease-in-out 3 !important;transform-origin:80px 58px}",
    ".pose-walk .p-dust{visibility:visible}",
    "@keyframes bd-waddle{0%,100%{transform:translateY(0) rotate(-5deg)}50%{transform:translateY(-5px) rotate(5deg)}}",
    "@keyframes bd-sit{0%{transform:translateY(-10px)}55%{transform:translateY(2px) scale(1.12,.84)}100%{transform:none}}",
    "@keyframes bd-hop{0%,100%{transform:translateY(0)}40%{transform:translateY(-10px)}}",
    "@keyframes bd-wave{0%,100%{transform:rotate(0)}50%{transform:rotate(-40deg)}}",
```

and replace the reduced-motion line with:

```js
    "@media (prefers-reduced-motion: reduce){.b-move,.p-bang,.zz,.cf,.du,.b-arm,.pose-walk .b-move,.pose-sit .b-move,.pose-wave .b-move,.pose-wave .b-arm-r{animation:none !important}}"
```

- [ ] **Step 6: Render again and check it passes**

```bash
"$CHROME" --headless=new --disable-gpu --dump-dom "file://$PWD/tests/website/buddy-poses.html" 2>/dev/null | grep -c 'ERROR'
"$CHROME" --headless=new --disable-gpu --hide-scrollbars --window-size=1000,460 --screenshot=/tmp/buddy-poses.png "file://$PWD/tests/website/buddy-poses.html"
```
Expected: `0`. Then open `/tmp/buddy-poses.png` and check it shows 3 rows × 8 buddies:
- column 2 is mirrored
- the sit column is squashed
- the wave column has a raised arm (Blobby and Bolt)
- no character is clipped

- [ ] **Step 7: Commit**

```bash
git add website/assets/buddy.js tests/website/buddy-poses.html
git commit -m "Let Buddy face either way, walk, sit, wave and follow the cursor"
```

---

### Task 4: The shared stylesheet in the B look

**Files:**
- Rewrite: `website/assets/site.css`

- [ ] **Step 1: Start from the mockup's CSS, without its old Buddy stage**

```bash
M=docs/superpowers/specs/assets/landing-b-mockup.html
cp website/assets/site.css /tmp/site-legacy.css
{
  echo '/* Session Watch: product-page look (spec: docs/superpowers/specs/2026-12-05-landing-design-b.md). */'
  sed -n '10,303p' "$M"     # :root … privacy
  sed -n '344,405p' "$M"    # pricing … footer (lines 304–343 were the old Buddy stage)
} > website/assets/site.css
grep -n '</\?style' website/assets/site.css   # expected: no output
```

Check that every animation still has its keyframes:

```bash
for k in $(grep -oE 'animation:[a-z-]+' website/assets/site.css | cut -d: -f2 | sort -u); do
  grep -q "@keyframes $k" website/assets/site.css || echo "missing keyframes: $k"
done
```
Expected: no output. If any are missing, copy only that `@keyframes` line back from mockup lines 323–337.

- [ ] **Step 2: Make `.price` work with `billing.js`**

`billing.js` writes `$6<small>/month</small>` (and an optional `<span class="strike">`) into `[data-price]`. Replace the three `.price` rules with:

```css
.price{margin:14px 0 4px;display:flex;align-items:baseline;gap:6px;font-size:46px;font-weight:700;letter-spacing:-.04em;line-height:1}
.price small{color:var(--faint);font-size:15px;font-weight:400;letter-spacing:0}
.price .strike{text-decoration:line-through;color:var(--faint);font-size:.5em;margin-right:6px}
```

- [ ] **Step 3: Append the agent row, the Buddy seats and the companion**

```css
/* ---------- agents ---------- */
.agents{list-style:none;padding:0;margin:26px auto 0;display:flex;flex-wrap:wrap;gap:10px;justify-content:center}
.agent{display:inline-flex;align-items:center;gap:8px;padding:8px 14px;border-radius:999px;border:1px solid var(--line-2);background:rgba(255,255,255,.03);font-size:14px;font-weight:600}
.agent em{font-style:normal;font-weight:500;font-size:12px;color:var(--faint)}
.agent.live{border-color:rgba(120,191,120,.45)}
.agent.live em{color:var(--green)}
.agent-dot{width:8px;height:8px;border-radius:50%;background:var(--green);box-shadow:0 0 0 4px rgba(120,191,120,.15)}
.agent.soon{color:var(--dim);border-style:dashed}

/* ---------- Buddy seats ---------- */
.seats{display:grid;grid-template-columns:repeat(3,1fr);gap:24px;margin-top:64px}
.seat{margin:0;text-align:center}
.seat-spot{position:relative;width:150px;height:150px;margin:0 auto}
.seat-spot::before{content:"";position:absolute;left:50%;bottom:-8px;width:170px;height:30px;transform:translateX(-50%);border-radius:50%;background:radial-gradient(closest-side,rgba(217,119,87,.30),transparent)}
.seat-host,.seat-ghost{position:absolute;inset:0}
.seat-host .cmp-pet{width:100%;height:100%;cursor:pointer}
.seat-ghost{opacity:0;transition:opacity .4s;filter:brightness(0) invert(1);pointer-events:none}
.seat-ghost .b-props{display:none}
.seat-ghost .b-move,.seat-ghost .b-arm{animation:none !important}
.seat.is-away .seat-ghost{opacity:.1}
.seat.is-away .seat-spot{outline:1.5px dashed var(--line-2);outline-offset:8px;border-radius:50%}
.seat figcaption{margin-top:26px;display:grid;gap:4px}
.seat figcaption b{font-size:20px}
.seat figcaption span{color:var(--dim);font-size:15px}
.seat-away{display:none;font-style:normal;font-size:13px;color:var(--clay-soft)}
.seat.is-away .seat-away{display:block}
.seat-say{position:absolute;left:50%;top:-22px;transform:translate(-50%,6px);opacity:0;padding:4px 10px;border-radius:10px;background:#fff;color:#111;font-size:13px;font-weight:600;transition:opacity .2s,transform .25s;pointer-events:none;white-space:nowrap}
.seat.say .seat-say{opacity:1;transform:translate(-50%,0)}
.buddy-canvas{width:100%;height:100%;display:block;overflow:visible}
.moods{display:flex;flex-wrap:wrap;gap:8px;justify-content:center;margin-top:48px}
.moods button{font:inherit;font-size:14px;font-weight:500;padding:8px 16px;border-radius:999px;border:1px solid var(--line-2);background:rgba(255,255,255,.04);color:var(--dim);cursor:pointer}
.moods button[aria-pressed="true"]{background:#fff;color:#111;border-color:#fff}

/* ---------- Buddy companion (fixed, desktop only) ---------- */
.cmp{position:fixed;left:0;bottom:14px;z-index:60;width:96px;opacity:0;pointer-events:none;transition:opacity .2s;will-change:transform}
.cmp.on{opacity:1;pointer-events:auto}
.cmp.fade{opacity:0}
.cmp .cmp-pet{width:96px;height:96px}
.cmp-pet{display:block;padding:0;border:0;background:none;cursor:grab;transform-origin:50% 100%;touch-action:none;border-radius:20px}
.cmp-pet:active{cursor:grabbing}
.cmp-x{position:absolute;top:-6px;right:-6px;width:24px;height:24px;border-radius:50%;border:1px solid var(--line-2);background:rgba(20,18,26,.92);color:var(--dim);font:inherit;font-size:15px;line-height:1;cursor:pointer;opacity:0;transition:opacity .15s}
.cmp:hover .cmp-x,.cmp-x:focus-visible{opacity:1}
.cmp-bubble{position:absolute;bottom:calc(100% + 4px);left:50%;width:max-content;max-width:270px;opacity:0;pointer-events:none;transform:translate(-50%,6px) scale(.96);transform-origin:50% 100%;transition:opacity .2s,transform .25s cubic-bezier(.2,.9,.3,1.3)}
.cmp-bubble.show{opacity:1;pointer-events:auto;transform:translate(-50%,0)}
.cmp-bubble.to-left{left:auto;right:0;transform:translateY(6px) scale(.96);transform-origin:100% 100%}
.cmp-bubble.to-left.show{transform:none}
.cmp-note{display:flex;gap:10px;align-items:flex-start;text-align:left;padding:10px 14px;border-radius:14px;border:1px solid var(--line-2);background:rgba(28,26,36,.96);-webkit-backdrop-filter:blur(12px);backdrop-filter:blur(12px);color:var(--ink);font:inherit;font-size:13.5px;line-height:1.35;box-shadow:0 14px 36px rgba(0,0,0,.5);cursor:pointer}
.cmp-note i{flex:none;width:8px;height:8px;border-radius:50%;margin-top:5px;background:var(--mood,#33C79E)}
.cmp-note b{display:block;font-weight:600}
.cmp-note span{color:var(--dim)}
.cmp-bubble.m-needsyou{--mood:#FF9E1A}.cmp-bubble.m-error{--mood:#ED424D}.cmp-bubble.m-celebrating{--mood:#9E66F2}
@media (max-width:699px){.cmp{display:none}.seats{grid-template-columns:1fr;gap:44px}}
```

- [ ] **Step 4: Append the legacy page components**

The 8 sub-pages use these classes. Restyle them for B by copying their rules from `/tmp/site-legacy.css`, appended under `/* ---------- page components ---------- */`, with these changes:
- Copy rules only for these selectors (and their `:hover`, child and media-query variants): `page-head`, `crumb`, `section-head`, `install-options`, `install-card`, `price-card`, `amount`, `trial`, `tabs`, `tab`, `tab-pane`, `copyline`, `copy-btn`, `badge-green`, `badge-yellow`, `callout`, `steps`, `kv`, `toc`, `table-scroll`, `row-head`, `yes`, `no`, `note`, `tiny`, `small`, `dim`, `mid`, `spacer`, `stack`, `grid`, `glyph`, `toast`, `code-msg`, `row-ctas`, `hairline-top`, `foot-note`.
- Do **not** copy `nav*`, `brand`, `btn*`, `wrap`, `eyebrow`, `badge` (base), `hero*`, `faq*`, `foot-grid`, `term*`, `buddy*`, `body`, `h1–h3`, `:root`. B defines these.
- In the copied rules, `var(--mono)` becomes `var(--sans)`, except in `copyline`, `kv`, `code`, `amount` and `toc`. Remove `text-transform:lowercase`. `var(--hairline)` becomes `var(--line)`; `var(--wash)` becomes `rgba(255,255,255,.04)`; `var(--track)` becomes `rgba(255,255,255,.08)`. The other variables the legacy rules use (`--bg`, `--clay`, `--dim`, `--faint`, `--green`, `--ink`, `--mono`, `--panel`, `--panel-2`, `--purple`, `--red`, `--yellow`) already exist in B's `:root`.
- Add the old button names as aliases, and the top gap that the fixed nav needs:

```css
.btn-primary{background:#fff;color:#111;box-shadow:0 8px 30px rgba(255,255,255,.12)}
.btn-primary:hover{background:#f0ece8}
.btn-outline{border:1px solid var(--line-2);color:var(--ink);background:rgba(255,255,255,.03)}
.btn-outline:hover{background:rgba(255,255,255,.07)}
.page{position:relative;z-index:1;padding-top:120px}
.badge{display:inline-block;font-size:12px;font-weight:600;padding:2px 9px;border-radius:999px;border:1px solid var(--line-2);color:var(--dim)}
```

Then check that every undefined variable was handled:

```bash
for v in $(grep -oE 'var\(--[a-z0-9-]+' website/assets/site.css | cut -c5- | sort -u); do
  grep -qE "^\s*$v:" website/assets/site.css || echo "undefined: $v"
done
```
Expected: no output. If a variable is reported, replace it with the closest B token (`--line`, `--line-2`, `--panel`), not a new variable.

- [ ] **Step 5: Commit**

```bash
git add website/assets/site.css
git commit -m "Rewrite the shared stylesheet in the product-page look"
```

---

### Task 5: Landing page script

**Files:**
- Create: `website/assets/landing.js`

- [ ] **Step 1: Write it**

```js
/* Landing page chrome: nav background on scroll, and the reveal-on-scroll.
   Hero content is revealed straight away so it never depends on the observer. */
(function () {
  "use strict";
  var nav = document.getElementById("nav");
  function onScroll() { if (nav) nav.classList.toggle("scrolled", window.scrollY > 8); }
  window.addEventListener("scroll", onScroll, { passive: true });
  onScroll();

  var els = Array.prototype.slice.call(document.querySelectorAll(".reveal"));
  var hero = els.filter(function (el) { return el.closest(".hero"); });
  requestAnimationFrame(function () { hero.forEach(function (el) { el.classList.add("in"); }); });

  var rest = els.filter(function (el) { return hero.indexOf(el) < 0; });
  if (!("IntersectionObserver" in window)) { rest.forEach(function (el) { el.classList.add("in"); }); return; }
  var io = new IntersectionObserver(function (entries) {
    entries.forEach(function (e) {
      if (e.isIntersecting) { e.target.classList.add("in"); io.unobserve(e.target); }
    });
  }, { rootMargin: "0px 0px -8% 0px", threshold: 0.12 });
  rest.forEach(function (el) { io.observe(el); });
})();
```

- [ ] **Step 2: Commit**

```bash
git add website/assets/landing.js
git commit -m "Add the landing page's nav and reveal script"
```

---

### Task 6: Rebuild `index.html`

**Files:**
- Rewrite: `website/index.html`

- [ ] **Step 1: Start from the mockup body**

```bash
M=docs/superpowers/specs/assets/landing-b-mockup.html
cp website/index.html /tmp/index-legacy.html
{ sed -n '1,7p' "$M"; sed -n '407,874p' "$M"; printf '\n</body>\n</html>\n'; } > website/index.html
```

That keeps the head start, `</head>`, the body through `</footer>`, and closes the document. It drops the inline `<style>` (mockup lines 9–406) and `<script>` (876–898).

- [ ] **Step 2: Replace the head (lines 1–7 plus `</head>`)**

Everything from `<!DOCTYPE html>` to `</head>` becomes:

```html
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>Session Watch: every coding agent, back the moment the cap resets</title>
<meta name="description" content="Session Watch watches the usage limits on every coding-agent account on your Mac and resumes every chat that stopped on one the moment it resets. Works with Claude Code and the Claude desktop app today, with more agents on the way.">
<meta property="og:title" content="Session Watch: every coding agent, back the moment the cap resets">
<meta property="og:description" content="Every chat on every account comes back when its limit resets, verified against the transcript. Claude Code and the Claude desktop app today; more agents on the way.">
<meta property="og:type" content="website">
<meta property="og:url" content="https://sessionwatch.lajward.co/">
<meta property="og:image" content="https://sessionwatch.lajward.co/assets/og.png">
<meta property="og:image:width" content="1200">
<meta property="og:image:height" content="630">
<meta property="og:image:alt" content="Session Watch: an overview of three accounts, one limited, with a queue of chats that resume when it resets.">
<meta name="twitter:card" content="summary_large_image">
<link rel="icon" href="assets/icon.svg" type="image/svg+xml">
<link rel="stylesheet" href="assets/site.css">
<script>document.documentElement.classList.add("js");</script>
</head>
```

- [ ] **Step 3: Nav links**

In `<nav class="nav" id="nav">`, change the links to:

```html
      <a href="#limits">Features</a>
      <a href="#pricing">Pricing</a>
      <a href="#faq">FAQ</a>
      <a href="docs.html">Docs</a>
      <a class="btn btn-white btn-sm" href="download.html">Download</a>
```

- [ ] **Step 4: Hero copy and the agent row**

- Eyebrow text: `For Mac and iPhone · Works with Claude today`
- `<h1>`: `Every coding agent. Every account. Back the moment the cap resets.`
- `.lede`: `Session Watch watches the usage limits on every account and org you run. When one resets, it resumes <b>every</b> chat that stopped on it, even the ones whose window you closed hours ago, then reads the transcript to make sure each one really came back. Today that means Claude Code in any terminal and the Claude desktop app.`
- In `.ctas`, remove `id="download"`. The first button's `href` becomes `download.html`; the second keeps `#limits`.
- Right after `<span class="hero-note …">…</span>`, insert:

```html
  <ul class="agents reveal d3" aria-label="Agents">
    <li class="agent live"><span class="agent-dot" aria-hidden="true"></span>Claude Code + desktop app<em>Supported</em></li>
    <li class="agent soon">Codex<em>Coming soon</em></li>
    <li class="agent soon">Gemini CLI<em>Coming soon</em></li>
    <li class="agent soon">Cursor<em>Coming soon</em></li>
  </ul>
```

- [ ] **Step 5: Anchors for the companion's notifications**

In `#limits`, give the forecast card `id="forecast"`. It is the `<div class="card">` whose header reads `Labs · 5-hour window`. Give the `<div class="card verify">` (header `After the reset · Acme`) `id="resume"`. Check:

```bash
grep -c 'id="forecast"\|id="resume"\|id="mac"\|id="phone"' website/index.html
```
Expected: `4`.

- [ ] **Step 6: Claude wording pass**

Run `grep -n 'Claude' website/index.html`. For each hit, keep it if the fact is Claude-specific: the desktop app and its profiles, Claude Code, the 5-hour/weekly caps, `autoContinueAtUsageLimit`, Anthropic or trademark lines. Otherwise make it neutral, e.g. "every Claude chat" becomes "every chat". In the `#limits` intro, add the sentence: `For Claude, that means the 5-hour and weekly caps.`

- [ ] **Step 7: Replace the Buddy section**

Replace everything from `<section class="sec wrap" id="buddy">` to its closing `</section>` with:

```html
<section class="sec wrap" id="buddy">
  <div class="center reveal">
    <span class="kicker">Buddy</span>
    <h2>A little friend who knows what your chats are doing.</h2>
    <p class="intro">Buddy lives above your Dock, in the menu bar or on the Dock tile. It walks while chats work, sleeps when all is quiet, and jumps up waving when a chat needs you. Click it and you're in that chat. Pick one of three characters; on iPhone, Buddy sits above your chat list.</p>
  </div>
  <div class="seats reveal d1" id="seats">
    <figure class="seat" data-char="blobby">
      <div class="seat-spot"><div class="seat-ghost" aria-hidden="true"></div><div class="seat-host"></div><span class="seat-say" aria-hidden="true">Home!</span></div>
      <figcaption><b>Blobby</b><span>The mint blob. Soft, loyal, a little dramatic.</span><em class="seat-away"></em></figcaption>
    </figure>
    <figure class="seat" data-char="pixel">
      <div class="seat-spot"><div class="seat-ghost" aria-hidden="true"></div><div class="seat-host"></div><span class="seat-say" aria-hidden="true">Home!</span></div>
      <figcaption><b>Pixel</b><span>The retro critter. Eight bits, all heart.</span><em class="seat-away"></em></figcaption>
    </figure>
    <figure class="seat" data-char="bolt">
      <div class="seat-spot"><div class="seat-ghost" aria-hidden="true"></div><div class="seat-host"></div><span class="seat-say" aria-hidden="true">Home!</span></div>
      <figcaption><b>Bolt</b><span>The little robot. Calm, precise, glows when it's thinking.</span><em class="seat-away"></em></figcaption>
    </figure>
  </div>
  <div class="moods reveal d2" role="group" aria-label="Try Buddy's moods">
    <button type="button" data-mood="sleeping" aria-pressed="false">Sleeping</button>
    <button type="button" data-mood="busy" aria-pressed="true">Working</button>
    <button type="button" data-mood="needsyou" aria-pressed="false">Needs you</button>
    <button type="button" data-mood="celebrating" aria-pressed="false">Celebrating</button>
    <button type="button" data-mood="error" aria-pressed="false">Error</button>
  </div>
</section>
```

- [ ] **Step 8: Pricing hooks for `billing.js`**

In `#pricing`, change the three paid prices to:

```html
<div class="price" data-price="pro_monthly">$6<small>/month</small></div>
<div class="price" data-price="pro_yearly">$48<small>/year</small></div>
<div class="price" data-price="lifetime">$119<small> once</small></div>
```

Change the free tier to `<div class="price">$0</div>`. All four plan buttons link to `pricing.html` (checkout and discount codes live there), except Free, which links to `download.html`.

- [ ] **Step 9: FAQ entry**

Insert this as the first `<details>` in `#faq`:

```html
    <details>
      <summary>Which agents does it support?<span class="pm" aria-hidden="true"></span></summary>
      <div class="ans"><p>Today: Claude Code in any terminal, and the Claude desktop app with every profile you run. Codex, Gemini CLI and Cursor are on the roadmap. Each will land in the changelog when it ships; we won't promise a date before then.</p></div>
    </details>
```

- [ ] **Step 10: Final CTA, footer and scripts**

- In the final CTA: `href="download.html"` for Download and `href="docs.html"` for the docs link.
- Replace the `<footer>…</footer>` block with the shared footer:

```html
<footer>
  <div class="wrap">
    <div class="foot">
      <a class="brand" href="index.html"><span class="brand-mark" aria-hidden="true">✻</span>Session Watch</a>
      <nav class="foot-links" aria-label="Footer">
        <a href="download.html">Download</a><a href="pricing.html">Pricing</a><a href="docs.html">Docs</a><a href="changelog.html">Changelog</a><a href="support.html">Support</a><a href="privacy.html">Privacy</a><a href="terms.html">Terms</a><a href="https://github.com/rashid2003/claude-watch" rel="noopener">GitHub</a><a href="mailto:hello@lajward.dev">hello@lajward.dev</a>
      </nav>
    </div>
    <p class="legal">© 2026 Lajward · Session Watch is an independent tool, not affiliated with or endorsed by Anthropic, OpenAI, Google or Anysphere. Claude is a trademark of Anthropic, PBC.</p>
  </div>
</footer>
```

- After the footer, before `</body>`:

```html
<script src="assets/landing.js"></script>
<script src="assets/billing.js"></script>
<script src="assets/buddy.js"></script>
<script src="assets/companion-core.js"></script>
<script src="assets/companion.js"></script>
```

- Remaining `href="#"` placeholders from the mockup point to the matching page (`docs.html`, `changelog.html`, …). Check:

```bash
grep -c 'href="#"' website/index.html
```
Expected: `0`.

- [ ] **Step 11: Screenshot check**

```bash
"$CHROME" --headless=new --disable-gpu --hide-scrollbars --force-prefers-reduced-motion --window-size=1440,6000 --screenshot=/tmp/index-1440.png "file://$PWD/website/index.html"
```

Open `/tmp/index-1440.png`. Expected:
- the hero has the new headline and the agent row
- every section has its content
- the Buddy section shows three seats; the companion's seat may be filled or empty

- [ ] **Step 12: Commit**

```bash
git add website/index.html
git commit -m "Rebuild the landing page in the product-page look, agent-first"
```

---

### Task 7: Companion on screen (wander, bubbles, drag, hide)

**Files:**
- Create: `website/assets/companion.js`

- [ ] **Step 1: Write the companion**

```js
/* Buddy on the landing page: the companion that walks along the bottom of the screen showing
   notifications, and its seat in the Buddy section. Needs buddy.js and companion-core.js.
   Spec: docs/superpowers/specs/2026-12-05-landing-design-b.md ("Buddy"). */
(function () {
  "use strict";
  var B = window.Buddy, C = window.CompanionCore;
  var seatsEl = document.getElementById("seats");
  if (!B || !C || !seatsEl) return;

  var BOTTOM = 14;                               // px, matches .cmp { bottom }
  var reduced = window.matchMedia("(prefers-reduced-motion: reduce)");
  var wide = window.matchMedia("(min-width: 700px)");
  var HIDE_KEY = "sw-buddy-hidden", CHAR_KEY = "sw-buddy-char";

  function store(k, v) { try { if (v == null) return sessionStorage.getItem(k); sessionStorage.setItem(k, v); } catch (e) { return null; } }

  var charName = store(CHAR_KEY);
  if (C.CHARACTERS.indexOf(charName) < 0) { charName = C.pickCharacter(Math.random()); store(CHAR_KEY, charName); }
  var name = C.NAMES[charName];

  /* ---------- seats ---------- */
  var seats = {};
  Array.prototype.forEach.call(seatsEl.querySelectorAll(".seat"), function (s) {
    var n = s.getAttribute("data-char");
    seats[n] = { el: s, spot: s.querySelector(".seat-spot"), host: s.querySelector(".seat-host"), ghost: s.querySelector(".seat-ghost") };
    if (n !== charName) B.mount(seats[n].host, n, "busy");
  });
  var mySeat = seats[charName];
  if (!mySeat) return;
  B.mount(mySeat.ghost, charName, "busy");
  B.setPose(mySeat.ghost, null);
  mySeat.el.querySelector(".seat-away").textContent = name + " is out on your screen ↘";

  /* ---------- the one pet element that moves between the screen and its seat ---------- */
  var pet = document.createElement("button");
  pet.type = "button";
  pet.className = "cmp-pet";
  pet.setAttribute("aria-label", name + ", the Session Watch buddy. Show a notification");
  var petHost = document.createElement("div");
  petHost.style.cssText = "width:100%;height:100%";
  pet.appendChild(petHost);
  B.mount(petHost, charName, "busy");

  var layer = document.createElement("div");
  layer.className = "cmp";
  var bubble = document.createElement("div");
  bubble.className = "cmp-bubble";
  bubble.setAttribute("role", "status");
  bubble.setAttribute("aria-live", "polite");
  var closeBtn = document.createElement("button");
  closeBtn.type = "button";
  closeBtn.className = "cmp-x";
  closeBtn.setAttribute("aria-label", "Hide " + name + " for this visit");
  closeBtn.textContent = "×";
  layer.appendChild(bubble);
  layer.appendChild(pet);
  layer.appendChild(closeBtn);
  document.body.appendChild(layer);

  var st = {
    mode: "out",                 // out | walking | seated
    x: 0, homeX: 0, offset: 0, phase: 0,
    facingLeft: false,
    mood: "busy", seatMood: "busy",
    noteIdx: -1, noteTimer: 0, bubbleTimer: 0,
    paused: false,
    dismissed: store(HIDE_KEY) === "1",
    drag: null, suppressClick: false,
    ratio: 0, velocity: 0, jumped: false
  };

  function enabled() { return wide.matches && !st.dismissed; }
  function petSize() { return 96; }
  function minX() { return 8; }
  function maxX() { return window.innerWidth - petSize() - 8; }
  function place(x, y, scale) {
    st.x = x;
    layer.style.transform = "translate3d(" + x.toFixed(1) + "px," + (y || 0).toFixed(1) + "px,0)";
    pet.style.transform = scale && scale !== 1 ? "scale(" + scale.toFixed(3) + ")" : "";
  }
  function setMood(m) { st.mood = m; B.setMood(petHost, m); }
  function face(left) { st.facingLeft = left; B.setFacing(petHost, left); }

  /* ---------- notifications ---------- */
  function canTalk() { return st.mode === "out" && !st.paused && !document.hidden && enabled() && !st.drag; }

  function scheduleNote(ms) {
    clearTimeout(st.noteTimer);
    if (reduced.matches) return;          // reduced motion: bubbles only on click
    st.noteTimer = setTimeout(function () {
      if (canTalk()) showNote(); else scheduleNote(4000);
    }, ms == null ? C.nextDelay(Math.random()) : ms);
  }

  function showNote() {
    st.noteIdx = C.nextNote(st.noteIdx, Math.random());
    var n = C.NOTES[st.noteIdx];
    setMood(n.mood);
    bubble.textContent = "";
    var b = document.createElement("button");
    b.type = "button";
    b.className = "cmp-note";
    b.setAttribute("data-target", n.target);
    var dot = document.createElement("i"); dot.setAttribute("aria-hidden", "true");
    var txt = document.createElement("div");
    var t = document.createElement("b"); t.textContent = n.title;
    var r = document.createElement("span"); r.textContent = n.reason;
    txt.appendChild(t); txt.appendChild(r);
    b.appendChild(dot); b.appendChild(txt);
    bubble.appendChild(b);
    bubble.className = "cmp-bubble show m-" + n.mood + (st.x > window.innerWidth / 2 ? " to-left" : "");
    clearTimeout(st.bubbleTimer);
    st.bubbleTimer = setTimeout(hideNote, 6000);
    scheduleNote();
  }

  function hideNote() {
    clearTimeout(st.bubbleTimer);
    bubble.classList.remove("show");
    if (st.mode === "out") setMood(document.hidden ? "sleeping" : "busy");
  }

  bubble.addEventListener("click", function (e) {
    var b = e.target.closest(".cmp-note");
    if (!b) return;
    var el = document.querySelector(b.getAttribute("data-target"));
    hideNote();
    setMood("celebrating");
    setTimeout(function () { if (st.mode === "out") setMood("busy"); }, 1500);
    if (el) el.scrollIntoView({ behavior: reduced.matches ? "auto" : "smooth", block: "center" });
  });

  pet.addEventListener("click", function () {
    if (st.suppressClick) { st.suppressClick = false; return; }
    if (st.mode === "seated") { wave(); return; }
    if (st.mode === "out") showNote();
  });

  document.addEventListener("keydown", function (e) { if (e.key === "Escape") hideNote(); });

  closeBtn.addEventListener("click", function () {
    st.dismissed = true;
    store(HIDE_KEY, "1");
    hideNote();
    clearTimeout(st.noteTimer);
    seatInstant();
  });

  document.addEventListener("visibilitychange", function () {
    if (st.mode !== "out") return;
    if (document.hidden) { hideNote(); setMood("sleeping"); } else setMood("busy");
  });

  /* Quiet while the visitor is deciding: pricing and FAQ. */
  if ("IntersectionObserver" in window) {
    var quiet = new Set();
    var qio = new IntersectionObserver(function (es) {
      es.forEach(function (e) { if (e.isIntersecting) quiet.add(e.target); else quiet.delete(e.target); });
      st.paused = quiet.size > 0;
      if (st.paused) hideNote();
    }, { threshold: 0.3 });
    ["pricing", "faq"].forEach(function (id) { var el = document.getElementById(id); if (el) qio.observe(el); });
  }

  /* ---------- drag along the bottom ---------- */
  pet.addEventListener("pointerdown", function (e) {
    if (st.mode !== "out" || e.button !== 0) return;
    st.drag = { x0: e.clientX, from: st.x, moved: false };
    pet.setPointerCapture(e.pointerId);
  });
  pet.addEventListener("pointermove", function (e) {
    if (!st.drag) return;
    var dx = e.clientX - st.drag.x0;
    if (Math.abs(dx) > 4) { st.drag.moved = true; hideNote(); }
    if (st.drag.moved) { face(dx < 0); place(C.clamp(st.drag.from + dx, minX(), maxX())); }
  });
  function endDrag() {
    if (!st.drag) return;
    if (st.drag.moved) { st.homeX = st.x; st.offset = 0; st.phase = 0; st.suppressClick = true; }
    st.drag = null;
  }
  pet.addEventListener("pointerup", endDrag);
  pet.addEventListener("pointercancel", endDrag);

  /* ---------- eyes follow the cursor ---------- */
  window.addEventListener("pointermove", function (e) {
    if (st.mode === "walking") return;
    var r = pet.getBoundingClientRect();
    var x = (e.clientX - (r.left + r.width / 2)) / 300, y = (e.clientY - (r.top + r.height / 3)) / 300;
    B.look(petHost, st.facingLeft ? -x : x, y);
  }, { passive: true });

  /* ---------- wander loop ---------- */
  var last = 0;
  function tick(t) {
    var dt = last ? Math.min(50, t - last) : 16;
    last = t;
    if (st.mode === "out" && !st.drag && enabled()) {
      var lo = minX(), hi = maxX();
      st.homeX = C.clamp(st.homeX, lo, hi);
      if (st.mood === "busy" && !reduced.matches && !document.hidden) {
        st.phase += (dt / 1000) * 0.7;
        var w = C.wander(st.phase, C.reachFor(st.homeX, lo, hi));
        st.offset += (w.offset - st.offset) * (1 - Math.pow(0.75, dt / 33));
        face(w.facingLeft);
        B.setPose(petHost, "walk");
      } else {
        st.offset *= 0.9;
        if (Math.abs(st.offset) < 0.3) st.offset = 0;
        B.setPose(petHost, null);
      }
      place(C.clamp(st.homeX + st.offset, lo, hi));
    }
    requestAnimationFrame(tick);
  }

  /* ---------- seat: filled in by Task 8 ---------- */
  function seatInstant() {
    st.mode = "seated";
    layer.classList.remove("on");
    pet.style.transform = "";
    mySeat.host.appendChild(pet);
    mySeat.el.classList.remove("is-away");
    face(false);
    B.setPose(petHost, null);
    setMood(st.seatMood);
  }
  function wave() {
    B.setPose(petHost, "wave");
    setTimeout(function () { if (st.mode === "seated") B.setPose(petHost, null); }, 1200);
  }

  /* ---------- mood buttons ---------- */
  var moods = document.querySelector("#buddy .moods");
  if (moods) moods.addEventListener("click", function (e) {
    var b = e.target.closest("button[data-mood]");
    if (!b) return;
    st.seatMood = b.getAttribute("data-mood");
    Array.prototype.forEach.call(moods.querySelectorAll("button"), function (x) { x.setAttribute("aria-pressed", x === b ? "true" : "false"); });
    Object.keys(seats).forEach(function (n) { if (n !== charName) B.setMood(seats[n].host, st.seatMood); });
    if (st.mode === "seated") setMood(st.seatMood);
  });

  /* ---------- start ---------- */
  function start() {
    if (!enabled()) { seatInstant(); return; }
    mySeat.el.classList.add("is-away");
    st.homeX = window.innerWidth - petSize() - 40;
    place(st.homeX);
    layer.classList.add("on");
    scheduleNote(5000);
    requestAnimationFrame(tick);
  }
  start();

  /* Exposed for Task 8 (same file) */
  window.__swCompanion = { st: st, layer: layer, pet: pet, petHost: petHost, mySeat: mySeat, place: place,
    setMood: setMood, face: face, hideNote: hideNote, scheduleNote: scheduleNote, seatInstant: seatInstant,
    wave: wave, enabled: enabled, petSize: petSize, BOTTOM: BOTTOM, reduced: reduced, wide: wide };
})();
```

- [ ] **Step 2: Check in a browser**

Ask the user before starting any server. A static file needs none: open `file://$PWD/website/index.html` in Chrome at ≥ 1000px wide. Expected:
- a buddy at the bottom-right wandering left and right, facing its direction
- a bubble after about 5 s, then every 12–20 s
- clicking the bubble scrolls to its section
- dragging moves it
- `×` hides it and it appears seated in the Buddy section
- reload: a random character, and the hidden state kept for the tab
- no console errors

- [ ] **Step 3: Commit**

```bash
git add website/assets/companion.js
git commit -m "Add the Buddy companion: wander, notifications, drag and hide"
```

---

### Task 8: Walk to the seat and back

**Files:**
- Modify: `website/assets/companion.js`. Replace the line `/* Exposed for Task 8 (same file) */` and the `window.__swCompanion = …;` statement after it with the code below. Also delete the `__swCompanion` export; it is not needed once this is inline.

- [ ] **Step 1: Add the seat logic**

```js
  /* ---------- seat: arrive and leave ---------- */
  function animate(ms, step, done) {
    var t0 = performance.now();
    (function f(now) {
      var p = Math.min(1, (now - t0) / ms);
      step(p);
      if (p < 1) requestAnimationFrame(f); else done();
    })(t0);
  }
  function ease(p) { return p < 0.5 ? 2 * p * p : 1 - Math.pow(-2 * p + 2, 2) / 2; }

  /* Where the pet must be (layer coordinates) to stand exactly in its seat. */
  function seatTarget() {
    var r = mySeat.spot.getBoundingClientRect(), w = petSize();
    return { x: r.left + r.width / 2 - w / 2, y: r.bottom - (window.innerHeight - BOTTOM), scale: r.width / w };
  }

  function crossfade(fn) {
    layer.classList.add("fade");
    pet.style.transition = "opacity .2s"; pet.style.opacity = "0";
    setTimeout(function () {
      fn();
      requestAnimationFrame(function () { layer.classList.remove("fade"); pet.style.opacity = "1"; });
      setTimeout(function () { pet.style.transition = ""; }, 250);
    }, 200);
  }

  function seatIn() {
    seatInstant();
    mySeat.el.classList.add("say");
    B.setPose(petHost, "sit");
    setTimeout(function () { if (st.mode === "seated") wave(); }, 500);
    setTimeout(function () { mySeat.el.classList.remove("say"); }, 1700);
    decide();
  }

  function seatOut() {
    st.mode = "out";
    layer.insertBefore(pet, closeBtn);
    pet.style.transform = "";
    mySeat.el.classList.add("is-away");
    layer.classList.add("on");
    st.offset = 0; st.phase = 0;
    place(st.homeX);
    setMood("busy");
    scheduleNote();
    decide();
  }

  function arrive() {
    hideNote();
    clearTimeout(st.noteTimer);
    if (st.jumped || C.isFastScroll(st.velocity) || reduced.matches) { st.mode = "walking"; crossfade(seatIn); return; }
    st.mode = "walking";
    setMood("busy");
    var from = st.x, tgt = seatTarget();
    face(tgt.x < from);
    B.setPose(petHost, "walk");
    animate(C.walkDuration(tgt.x - from), function (p) {
      place(C.lerp(from, seatTarget().x, ease(p)), 0, 1);
    }, function () {
      var x0 = st.x;
      animate(520, function (p) {
        var t = seatTarget();
        place(C.lerp(x0, t.x, p), C.lerp(0, t.y, ease(p)) - Math.sin(Math.PI * p) * 46, C.lerp(1, t.scale, ease(p)));
      }, seatIn);
    });
  }

  function leave() {
    var r = pet.getBoundingClientRect();
    var offscreen = r.bottom < 0 || r.top > window.innerHeight;
    if (st.jumped || C.isFastScroll(st.velocity) || reduced.matches || offscreen) { st.mode = "walking"; crossfade(seatOut); return; }
    st.mode = "walking";
    var w = petSize(), sx = r.left + r.width / 2 - w / 2, sy = r.bottom - (window.innerHeight - BOTTOM), ss = r.width / w;
    layer.insertBefore(pet, closeBtn);
    place(sx, sy, ss);
    layer.classList.add("on");
    mySeat.el.classList.add("is-away");
    B.setPose(petHost, null);
    animate(480, function (p) {
      place(sx, C.lerp(sy, 0, ease(p)) - Math.sin(Math.PI * p) * 40, C.lerp(ss, 1, ease(p)));
    }, function () {
      face(st.homeX < st.x);
      B.setPose(petHost, "walk");
      var x0 = st.x;
      animate(C.walkDuration(st.homeX - x0), function (p) { place(C.lerp(x0, st.homeX, ease(p))); }, seatOut);
    });
  }

  function decide() {
    if (!enabled() || st.mode === "walking") return;
    var a = C.seatAction(st.mode, st.ratio);
    if (a === "arrive") arrive(); else if (a === "leave") leave();
  }

  /* Scroll speed and anchor jumps decide walk vs crossfade. */
  var lastY = window.scrollY, lastT = performance.now();
  window.addEventListener("scroll", function () {
    var now = performance.now();
    st.velocity = Math.abs(window.scrollY - lastY) / Math.max(1, now - lastT);
    lastY = window.scrollY; lastT = now;
  }, { passive: true });
  document.addEventListener("click", function (e) {
    var a = e.target.closest('a[href^="#"]');
    if (!a) return;
    st.jumped = true;
    setTimeout(function () { st.jumped = false; }, 1200);
  });

  if ("IntersectionObserver" in window) {
    new IntersectionObserver(function (es) {
      es.forEach(function (e) { st.ratio = e.intersectionRatio; });
      decide();
    }, { threshold: [0, 0.15, 0.3, 0.5, 0.75, 1] }).observe(seatsEl);
  }

  /* Crossing 700px: phones get no companion. */
  wide.addEventListener("change", function () {
    if (!wide.matches) { hideNote(); clearTimeout(st.noteTimer); if (st.mode !== "seated") seatInstant(); return; }
    if (st.dismissed) return;
    if (!st.homeX) st.homeX = window.innerWidth - petSize() - 40;
    if (st.mode === "seated" && st.ratio < 0.15) seatOut();
  });
```

Also change `start()` so that a first load with the seats already in view (a reload part-way down) seats at once: add `if (st.ratio >= 0.5) { seatInstant(); return; }` before `layer.classList.add("on");`. The observer fires its first callback asynchronously, so also call `decide()` at the end of `start()`.

- [ ] **Step 2: Check in a browser**

Open `file://$PWD/website/index.html` at ≥ 1000px. Check each of these:
1. Scroll slowly down to Buddy. The companion's seat shows a dashed ring and "Blobby is out on your screen ↘" (or Pixel or Bolt). At half visible, the companion walks along the bottom, hops up into the seat, squashes, waves, and "Home!" shows.
2. Scroll on down past the seats. It hops down and walks back to the bottom-right, and bubbles resume.
3. Scroll back up. It walks to the seat again.
4. Click Pricing in the nav, then scroll fast up and down through Buddy. It crossfades instead of walking.
5. Mood buttons change all three seated buddies, including the companion when seated.
6. Narrow the window below 700px: no companion, all three seated. Widen again: it walks out once the seats are off screen.
7. macOS System Settings › Accessibility › Display › Reduce motion on, then reload: no wandering, no auto bubbles, crossfades only.
8. No console errors.

- [ ] **Step 3: Commit**

```bash
git add website/assets/companion.js
git commit -m "Walk Buddy into its seat when the section scrolls in, and back out"
```

---

### Task 9: Restyle the other 8 pages

**Files:**
- Modify: `website/pricing.html`, `download.html`, `docs.html`, `changelog.html`, `support.html`, `privacy.html`, `terms.html`, `thanks.html`

- [ ] **Step 1: Remove Google Fonts and add the js flag**

```bash
cd website
for f in pricing download docs changelog support privacy terms thanks; do
  perl -0pi -e 's{<link rel="preconnect" href="https://fonts\.googleapis\.com">\n}{}; s{<link rel="preconnect" href="https://fonts\.gstatic\.com" crossorigin>\n}{}; s{<link rel="stylesheet" href="https://fonts\.googleapis\.com/[^"]*">\n}{}' $f.html
done
grep -l googleapis *.html   # expected: no output
cd ..
```

- [ ] **Step 2: Replace the nav on each page**

On each page, replace `<nav class="nav">…</nav>` (the first nav block) with the block below. Mark the current page's link with `aria-current="page"`:

```html
<nav class="nav" id="nav" aria-label="Main">
  <div class="nav-in">
    <a class="brand" href="index.html"><span class="brand-mark" aria-hidden="true">✻</span>Session Watch</a>
    <div class="nav-links">
      <a href="index.html#limits">Features</a>
      <a href="pricing.html">Pricing</a>
      <a href="docs.html">Docs</a>
      <a href="changelog.html">Changelog</a>
      <a href="support.html">Support</a>
      <a class="btn btn-white btn-sm" href="download.html">Download</a>
    </div>
  </div>
</nav>
<div class="glow-bg" aria-hidden="true"></div>
```

Then wrap the page's main content, everything between the nav and `<footer>`, in `<main class="page">…</main>`. If the page already has a `<main>`, add `class="page"` to it.

- [ ] **Step 3: Replace the footer on each page**

Use the same `<footer>` block as index.html (Task 6 Step 10), with the same `© … Anthropic, OpenAI, Google or Anysphere …` line.

- [ ] **Step 4: Sentence-case the chrome**

On each page, convert to sentence case:
- `<h1>`–`<h3>`
- button labels
- `<label>` text
- badge text
- table header cells

Body sentences, code, commands and prices stay unchanged. Examples: "subscribe monthly" becomes "Subscribe monthly", "pick your way in." becomes "Pick your way in.", "email for your license (optional — stripe asks anyway)" becomes "Email for your license (optional, Stripe asks anyway)".

- [ ] **Step 5: Claude wording pass**

Run `grep -n 'Claude' website/{pricing,download,docs,changelog,support,privacy,terms,thanks}.html`. Apply the same rule as Task 6 Step 6: keep it where the fact is Claude-specific, otherwise make it neutral. Do not mention Codex, Gemini or Cursor on these pages.

- [ ] **Step 6: Keep the scripts each page already loads**

`pricing.html` still loads `assets/billing.js`. `download.html` and `docs.html` still load `assets/ui.js`. Check:

```bash
grep -c 'billing.js' website/pricing.html; grep -c 'ui.js' website/download.html
```
Expected: `1` and `1`.

- [ ] **Step 7: Commit**

```bash
git add website/*.html
git commit -m "Move the other pages to the new nav, footer and look"
```

---

### Task 10: The check script

**Files:**
- Create: `scripts/site-check.sh`

- [ ] **Step 1: Write it**

```bash
#!/usr/bin/env bash
# Checks website/ and takes screenshots. Usage: scripts/site-check.sh [out_dir]
set -uo pipefail
cd "$(dirname "$0")/.."
OUT="${1:-${TMPDIR:-/tmp}/site-check}"
mkdir -p "$OUT"
CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
fail=0
bad() { echo "FAIL: $*"; fail=1; }
ok() { echo "ok:   $*"; }

# 1. Nothing is loaded from another host (links, og:image and billing's API fetch are fine).
if grep -nE '<(script|img|iframe|source)[^>]+src="https?://|<link[^>]+href="https?://[^"]*"[^>]*rel="(stylesheet|preconnect)"|<link[^>]+rel="(stylesheet|preconnect)"[^>]+href="https?://' website/*.html; then
  bad "external load in html"; else ok "no external loads in html"; fi
if grep -nE '@import|url\(["'"'"']?https?:' website/assets/*.css; then bad "external load in css"; else ok "no external loads in css"; fi

# 2. Future agents only on the landing page, and only next to "coming soon" or "roadmap".
files=$(grep -lE 'Codex|Gemini|Cursor' website/*.html | grep -v '^website/index.html$' || true)
[ -z "$files" ] && ok "future agents only on index" || bad "future agents named in: $files"
if grep -nE 'Codex|Gemini|Cursor' website/index.html | grep -viE 'coming soon|roadmap|affiliated'; then
  bad "future agent named without 'coming soon' or 'roadmap'"; else ok "future agents always marked"; fi

# 3. Only the known addresses appear.
extra=$(grep -ohE '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[a-z]{2,}' website/*.html | sort -u | grep -vE '^(hello@lajward\.dev|you@example\.com)$' || true)
[ -z "$extra" ] && ok "only known email addresses" || bad "unexpected addresses: $extra"

# 4. billing.js hooks still exist.
for id in code-apply code-input code-msg email-input; do grep -q "id=\"$id\"" website/pricing.html || bad "pricing.html lost #$id"; done
for p in pro_monthly pro_yearly lifetime; do
  grep -q "data-price=\"$p\"" website/index.html || bad "index.html lost data-price=$p"
  grep -q "data-price=\"$p\"" website/pricing.html || bad "pricing.html lost data-price=$p"
  grep -q "data-checkout=\"$p\"" website/pricing.html || bad "pricing.html lost data-checkout=$p"
done
ok "billing hooks checked"

# 5. Every local link resolves (file, and #anchor where given).
for f in website/*.html; do
  for href in $(grep -oE 'href="[^"#:]*\.html(#[a-z0-9-]+)?"|href="#[a-z0-9-]+"' "$f" | sed 's/href="//;s/"$//'); do
    file="${href%%#*}"; anchor=""; [[ "$href" == *"#"* ]] && anchor="${href#*#}"
    target="$f"; [ -n "$file" ] && target="website/$file"
    [ -f "$target" ] || { bad "$f → $href (no file)"; continue; }
    [ -z "$anchor" ] || grep -q "id=\"$anchor\"" "$target" || bad "$f → $href (no #$anchor)"
  done
done
ok "links checked"

# 6. Unit tests.
node --test tests/website/ >"$OUT/unit.txt" 2>&1 && ok "unit tests" || { bad "unit tests (see $OUT/unit.txt)"; }

# 7. Screenshots: every page at 1440 and 375, reduced motion (shows final states).
for f in website/*.html; do
  n=$(basename "$f" .html)
  for w in 1440 375; do
    "$CHROME" --headless=new --disable-gpu --hide-scrollbars --force-prefers-reduced-motion \
      --user-data-dir="$OUT/chrome" --window-size=$w,5200 --virtual-time-budget=4000 \
      --screenshot="$OUT/$n-$w.png" "file://$PWD/$f" >/dev/null 2>&1 || bad "screenshot $n-$w"
  done
done
ok "screenshots in $OUT"

exit $fail
```

- [ ] **Step 2: Run it**

```bash
chmod +x scripts/site-check.sh
scripts/site-check.sh /tmp/site-check
```
Expected: every line `ok:`, exit code 0. Fix any `FAIL:` in the page it names, then run it again.

- [ ] **Step 3: Look at the screenshots**

Downscale before viewing: `sips -s format jpeg --resampleWidth 720 /tmp/site-check/<page>-<w>.png --out /tmp/site-check/<page>-<w>.jpg`. For each of the 18 images check:
- the nav and footer are the new ones
- no section is blank
- no horizontal overflow at 375
- text is readable on the dark background

- [ ] **Step 4: Commit**

```bash
git add scripts/site-check.sh
git commit -m "Add a site check: links, claims, billing hooks, tests and screenshots"
```

---

### Task 11: README and wrap-up

**Files:**
- Modify: `website/README.md` (the `## Design` section)

- [ ] **Step 1: Rewrite the Design section**

```markdown
## Design

Product-page look (spec: `docs/superpowers/specs/2026-12-05-landing-design-b.md`, mockup next to it):
dark plum/graphite with clay glows, SF Pro / system sans for text and the system monospace font
for code, white pill buttons, clay `#D97757` accent. No web fonts or CDNs: nothing is loaded from
another host except the billing API.

The copy is agent-first: Claude Code and the Claude desktop app are supported today; Codex, Gemini CLI and
Cursor appear only as "coming soon" (hero agent row) and "on the roadmap" (FAQ). `scripts/site-check.sh`
enforces that.

**Buddy** (`assets/buddy.js`) is rebuilt in SVG from `Sources/WatchProtocol/BuddyArt.swift`: Blobby, Pixel and
Bolt, five moods, plus walk/sit/wave poses. On the landing page `assets/companion.js` (logic in
`assets/companion-core.js`, tests in `tests/website/`) puts one of them, chosen at random per visit, at the
bottom of the screen:
- it wanders and shows the app's notifications, each linking to its feature
- it walks into its empty seat when the Buddy section scrolls in, and back out when it leaves
- phones (< 700px) get no companion

Check everything with `scripts/site-check.sh` (needs Node 22 and Google Chrome).
```

- [ ] **Step 2: Final run**

Run `scripts/site-check.sh /tmp/site-check`. Expected: exit 0. Then go through Task 8 Step 2's browser checklist once more on the finished page.

- [ ] **Step 3: Commit**

```bash
git add website/README.md
git commit -m "Describe the new look and the Buddy companion in the website README"
```
