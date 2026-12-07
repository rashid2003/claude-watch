# Website redesign: direction B, agent-first

Date: 2026-12-05 · Branch: `feat/website-design-b` (from `feat/website-launch-copy`)
Mockup: `.superpowers/brainstorm/69716-1796421976/content/landing-b.html` (chosen over A and C)

> **Superseded in part (2026-12-07)** by `2026-12-07-launch-site.md`. The visual system, real-assets rule,
> split sections and Buddy below still hold. What changed: positioning (remote control from iPhone, no
> "every account" / cap-reset story, no Cursor; Codex and Gemini CLI are "planned"); the hero shows
> `mac-chats` with a **prompt card** (`#prompt-card`) instead of the reset card; the feature sections are
> follow (`#follow`), prompts (`#prompts`), new chats + several Macs (`#start`), privacy, the Mac app (`#mac`),
> Buddy, works with (`#works`), faq, download (`#get`); `pricing.html`, `thanks.html`, `billing.js` and
> `terminal.js` are gone; the companion's notes point at `#prompts`, `#follow` and `#mac` and pause on the
> FAQ and `#get`. Struck-through items below are the old plan.


## Goal

Rebuild the Session Watch site in the "Mac product page" look (mockup B), across all nine pages.
Position the product around coding agents, not Claude only, without claiming support that does
not exist yet.

## Positioning

- ~~**Hero headline:** "Every coding agent. Every account. Back the moment the cap resets."~~
- **Hero subline:** one short line on what it does; the agent row says what works today.
- **Agent row** directly under the hero CTAs:
  - `✓ Claude Code + desktop app` (live)
  - ~~`Codex` · `Gemini CLI` · `Cursor`, each tagged `coming soon`~~
- **Body copy** stays agent-neutral ("chat", "run", "agent", "account") except where a fact is
  Claude-specific. Those places say "Claude" explicitly:
  - the 5-hour and weekly caps
  - the "what Claude Code already does" comparison (`autoContinueAtUsageLimit`, v2.1.234)
  - desktop app profiles
- **Rule:** no sentence may say or imply that Codex, Gemini or Cursor work today. No ship date.
- **New FAQ entry**: "Which agents does it support?" Answer: Claude Code and the Claude desktop
  app today; Codex, Gemini CLI and Cursor are on the roadmap; no date promised.
- `<title>`, meta description and OG text change in the same way: agent-first, with Claude
  named as the agent supported today.

## Visual system (shared `website/assets/site.css`)

Taken from mockup B:
- **Background:** dark plum/graphite, with faint radial clay and plum glows behind the hero.
- **Fonts:** `-apple-system, "SF Pro Display", Inter, system-ui` for text, `ui-monospace` only
  for code and numbers.
- **Accent:** clay `#d97757`. Status colours green/yellow/red as in the app.
- **Buttons:** primary is a white pill with dark text; secondary is a text link with `›`.
- **Nav:** sticky, translucent, `backdrop-filter: blur`.
- **Reveal:** `.js .reveal` fades and lifts in via IntersectionObserver.
  - Without JS, or with `prefers-reduced-motion`, content is visible immediately.
  - Above-the-fold hero content must not depend on the observer firing.
- **Layout and contrast:** 1120px max width, layout holds down to 360px, body text contrast
  ≥ 4.5:1.
- **No external requests:** no web fonts, no CDNs.

## Landing visuals: only the real app (2026-12-06)

- **Every picture of the app is the app.** Screens are the real screenshots in `assets/shots/`
  (PNG + WebP, in `<picture>` with explicit width/height, `loading="lazy"` below the fold);
  Buddy is the real sprite art in `assets/buddy/`. No HTML mock-ups of app screens, no redrawn art.
- Mac shots float like a window: macOS's own rounded corners, a soft shadow and a clay glow.
  iPhone shots sit in a plain rounded outline (no glare, no hardware).
- Feature sections are split, not centred: copy (kicker, h2, intro, left-aligned, ~40%) beside the
  shot (~60%), alternating sides, the shot running ~72px into the page margin from 1240px; the
  feature grid sits under the pair, left-aligned. Stacked (copy first) under 1000px.
  - ~~Limits (copy left): `mac-overview-light` (`#forecast`), its caption explains the retry queue (`#resume`).~~
  - ~~Many accounts (shot left): `mac-chats` with `mac-allchats` in front.~~
  - This Mac (`#mac`, copy left): `mac-health`.
  - iPhone (`#phone`): heading and copy left-aligned, then `ios-chats`, `ios-prompt`, `ios-mac`
    centred (only the middle one under 760px). The comparison (`#fair`) heading is left-aligned too.
- **Hero** (2026-12-06, replacing a centred layout that read too much like myclaw.ai): two
  columns from 1000px, left-aligned.
  - Left: a small kicker ("Session Watch for Mac"); the headline in plain white with only
    "resets." in clay (no gradient text); the subline; "Download for Mac" (white pill) and "See how
    it works ›" (to `#limits`); the note line; the agent row under a hairline.
  - Right: `mac-overview-dark`, framed by its own corners and a plain shadow, running just off the
    right edge of the screen (only its frame and right margin are cut), with `buddy-pet` standing
    on its lower edge.
  - ~~Over the shot's lower-left corner, the **reset card** (`#reset-card`)~~ (replaced by the prompt card, see the note at the top): Acme, the account the
    shot shows limited, with its clock ticking 3:59:55 → 4:00:00, its pill going from
    "limited · 4:00am" to "reset", then its three stopped chats (the same names as in the shot:
    Refactor the billing worker, Migrate the D1 schema, Fix flaky invoice tests) flipping from
    "hit limit" to "resumed" one by one, and a small celebrating Buddy (the visitor's character,
    `data-buddy="current"`) with "3 of 3 back on Acme · checking replies". It holds, then plays
    again; it stops while off screen or in a hidden tab. The markup is the final state, which is
    what reduced motion and no-JS show; `landing.js` plays it. `role="img"` with one sentence as
    its label, so screen readers get the outcome and not the ticking.
  - Under 1000px it stacks: copy, then the shot with the card overlapping its lower edge.
  - No avatar arc, no centred-everything, no big radial glow: the background keeps only a faint
    clay glow behind the shot and a faint plum one at the top left.
- **Weight:** sprite sheets load only when shown and near the screen (`[data-buddy]` elements,
  mounted by buddy.js after `load`). `<head>` picks the visit's character and preloads only its
  busy sheet; the hero adds only that character's celebrating sheet (the reset card's Buddy).

## Pages

| Page | Change |
|---|---|
| `index.html` | Rebuilt from mockup B with the positioning above. Inline `<style>` moves into `site.css`; page-specific JS goes to `assets/ui.js` (already exists) or a new `assets/landing.js`. |
| `pricing.html`, `download.html`, `docs.html`, `changelog.html`, `support.html`, `privacy.html`, `terms.html`, `thanks.html` | Content unchanged except for Claude-only phrasing that is not Claude-specific. Nav, footer, buttons, cards and type move to the new classes. |

Behaviour to keep as it is:
- ~~`assets/billing.js`, with its checkout, discount code and `SW_CONFIG` override, and the element IDs it targets.~~
- `assets/buddy.js`, the art taken from the app; the landing's Buddy section uses it rather than the mockup's redrawn SVG.
- `og.png` / `og.svg`, regenerated only if the headline text in them changes.

## Buddy: on-screen companion and Buddy section

The app's Buddy (`Sources/WatchProtocol/BuddyArt.swift`, `Sources/ClaudeWatch/Buddy/BuddyPet.swift`)
is a desktop pet: it stands at the bottom of the screen, wanders while chats work, and shows a
speech bubble (title + reason, coloured by mood) when a chat needs you, breaks or finishes. The
site recreates it.

### Companion (desktop only, ≥ 700px wide; landing page only)

- **Character:** one of Blobby, Pixel or Bolt, picked at random per visit (`sessionStorage`),
  until the visitor picks one in the Buddy section.
  It is fixed at the bottom-right.
- **Idle:** blinks. **Working:** wanders left and right along the bottom (sine walk, reach ≤ 150px,
  as `BuddyPet.step()`), faces its direction of travel, legs cycle. **Hover:** eyes follow the
  cursor. **Tab hidden:** sleeping mood.
- **Notifications:** every 12–20 s (random), one bubble in the app's format, picked at random
  without immediate repeats. Each one is a real event type and links to the section that explains it:

  | Mood | Title · reason | Scrolls to |
  |---|---|---|
  | needs you | `acme` · `5-hour cap in ~30 min` | forecast / limits |
  | celebrating | `Acme is free again` · `resuming 3 chats` | auto-resume |
  | error | `ios pairing flow` · `limit hit again, back in queue` | verification |
  | needs you | `migrate d1 schema` · `Allow Bash: npm test?` | iPhone / prompts |
  | error | `swap at 6 GB` · `Chrome is using 4.1 GB` | Mac health |
  | celebrating | `refactor billing worker` · `Finished, verified` | verification |

- A bubble shows for 6 s, then the buddy goes back to working.
- ~~Bubbles pause while pricing or the FAQ is on screen, and while the companion is seated.~~
- **Click the buddy:** shows the next notification now.
- **Click a bubble:** smooth-scrolls to its section; the buddy celebrates.
- **Drag:** horizontal only, along the bottom; where it is dropped becomes its home for the visit.
- **`×` on hover:** hides the companion for the visit. The stage then shows it seated as normal.
- **Reduced motion:** no wandering or walking; bubbles only on click; stage changes are crossfades.
- **Accessibility:**
  - the companion is a `button` with an `aria-label`
  - bubbles go in an `aria-live="polite"` region
  - everything is reachable by keyboard; Esc dismisses the bubble

### Buddy section (landing page)

Two columns (one under 960px, the stage on top):
- **Left: the stage**, a 300px spot under a soft spotlight, holding the visitor's character with
  its name and one-line personality. It is the companion's seat.
- **The stage starts empty** while the companion is out: a dashed outline round the character's
  silhouette and "Blobby is out on your screen ↘" (the name follows the character).
- **Arrive:** when the stage is ≥ 50% in view, the companion walks from its home along the
  bottom edge to the stage, hops in (growing to fill it), squashes as it sits, the silhouette fades,
  and it waves with a "Home!" bubble. It is then moved into the stage, so it scrolls with the page.
- **Leave:** when the stage drops below 15% in view, it hops off, goes back to a fixed position
  and walks back to its home. Every re-entry repeats the arrival.
- **Fast jumps:** if the walk would take longer than the visitor's scroll (nav anchor, very fast
  scroll), it skips the walk and crossfades into or out of the stage.
- **Right:** kicker, h2 and intro, then the app's Buddy settings (`BuddySettings.swift`):
  - **Character picker:** three cards, each a live thumbnail and the name. Picking one swaps the
    one Buddy wherever it is (it shrinks away and the new one grows in) and saves it in
    `sessionStorage['sw-buddy-char']` for the visit. Thumbnails play the previewed mood, as in the app.
  - **Preview a mood:** sleeping, working, needs you, celebrating, error: sets the stage and thumbnails.
  - **Switches** (≥ 700px only): "On the screen" (off = the `×`), "Walks around while chats work"
    (the wander) and "Speech bubble with the chat name" (the notifications). The last two are
    disabled while it is off the screen, as in the app. Saved for the visit. The Dock and menu bar
    options are left out: the page has nothing they could change.

### Phones (< 700px)

- No companion. The Buddy section shows the stage, the picker and the mood buttons.

### Build

- New `website/assets/companion.js`; no libraries, only CSS transforms and `requestAnimationFrame`.
- Extend `website/assets/buddy.js`: a facing direction (mirror), a walk-legs cycle, and sit and wave
  poses. Keep the public API (`Buddy.mount`, `Buddy.setMood`) backward compatible.
- Only `index.html` loads `companion.js`.

## Out of scope

- Waitlist or email capture for future agents (needs a backend).
- Light theme.
- Deploying. Nothing is deployed until Rashid says so.

## Verification

1. Headless Chrome screenshots of every page at 1440 and 375 width, motion on and reduced. Every
   section visible, no horizontal scroll at 375.
2. `grep` checks:
   - no `http(s)://` loads except links, and no `@import` or font URLs
   - no "Codex/Gemini/Cursor" outside the agent row and FAQ
   - every one of them sits next to "coming soon" or "roadmap"
3. Account names only from the example set (personal/Personal, acme/Acme, labs/Labs, Side project).
4. ~~`billing.js` targets still exist (`grep` the IDs it queries).~~
5. Every link in the nav and footer resolves to an existing file.
6. Buddy, checked in a real browser (Claude in Chrome or manual):
   - the companion appears, wanders, and shows a bubble within 20 s
   - clicking a bubble scrolls to the right section
   - scrolling into the Buddy section walks it into the empty stage; scrolling out walks it back to its corner
   - picking a character swaps it on the stage and on the screen, and survives a reload
   - drag and `×` work
   - reduced motion and < 700px behave as specified
   - no console errors
