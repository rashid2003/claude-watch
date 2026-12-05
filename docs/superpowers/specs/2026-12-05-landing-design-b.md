# Website redesign: direction B, agent-first

Date: 2026-12-05 · Branch: `feat/website-design-b` (from `feat/website-launch-copy`)
Mockup: `.superpowers/brainstorm/69716-1796421976/content/landing-b.html` (chosen over A and C)

## Goal

Rebuild the Session Watch site in the "Mac product page" look (mockup B), across all nine pages.
Position the product around coding agents, not Claude only, without claiming support that does
not exist yet.

## Positioning

- **Hero headline:** "Every coding agent. Every account. Back the moment the cap resets."
- **Hero subline:** states what works today: Claude Code (any terminal) and the Claude desktop app.
- **Agent row** directly under the hero CTAs:
  - `✓ Claude Code + desktop app` (live)
  - `Codex` · `Gemini CLI` · `Cursor`, each tagged `coming soon`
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
- **Background:** dark plum/graphite, with radial clay and plum glows behind the hero.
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

## Pages

| Page | Change |
|---|---|
| `index.html` | Rebuilt from mockup B with the positioning above. Inline `<style>` moves into `site.css`; page-specific JS goes to `assets/ui.js` (already exists) or a new `assets/landing.js`. |
| `pricing.html`, `download.html`, `docs.html`, `changelog.html`, `support.html`, `privacy.html`, `terms.html`, `thanks.html` | Content unchanged except for Claude-only phrasing that is not Claude-specific. Nav, footer, buttons, cards and type move to the new classes. |

Behaviour to keep as it is:
- `assets/billing.js`, with its checkout, discount code and `SW_CONFIG` override, and the element IDs it targets.
- `assets/buddy.js`, the art taken from the app; the landing's Buddy section uses it rather than the mockup's redrawn SVG.
- `og.png` / `og.svg`, regenerated only if the headline text in them changes.

## Buddy: on-screen companion and Buddy section

The app's Buddy (`Sources/WatchProtocol/BuddyArt.swift`, `Sources/ClaudeWatch/Buddy/BuddyPet.swift`)
is a desktop pet: it stands at the bottom of the screen, wanders while chats work, and shows a
speech bubble (title + reason, coloured by mood) when a chat needs you, breaks or finishes. The
site recreates it.

### Companion (desktop only, ≥ 700px wide; landing page only)

- **Character:** one of Blobby, Pixel or Bolt, picked at random per visit (`sessionStorage`).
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
- Bubbles pause while pricing or the FAQ is on screen, and while the companion is seated.
- **Click the buddy:** shows the next notification now.
- **Click a bubble:** smooth-scrolls to its section; the buddy celebrates.
- **Drag:** horizontal only, along the bottom; where it is dropped becomes its home for the visit.
- **`×` on hover:** hides the companion for the visit. Its seat then shows it seated as normal.
- **Reduced motion:** no wandering or walking; bubbles only on click; seat changes are crossfades.
- **Accessibility:**
  - the companion is a `button` with an `aria-label`
  - bubbles go in an `aria-live="polite"` region
  - everything is reachable by keyboard; Esc dismisses the bubble

### Buddy section (landing page)

- Three seats side by side, each with the character's name, a one-line personality and a soft
  spotlight under it.
- **The companion's seat starts empty:** a dashed silhouette of that character, with the caption
  "Blobby is out on your screen ↘" (the name follows the chosen character).
- **Arrive:** when the section is ≥ 50% in view, the companion walks from its home along the
  bottom edge to the seat (FLIP from fixed position to the seat's rect, with a walking bob and
  facing flip), hops in, squashes as it sits, the silhouette fades, and it waves with a "Home!" bubble.
  It is then moved into the seat element, so it scrolls with the page.
- **Leave:** when the section drops below 15% in view, it hops off, goes back to a fixed position
  and walks back to its home. Every re-entry repeats the arrival.
- **Fast jumps:** if the walk would take longer than the visitor's scroll (nav anchor, very fast
  scroll), it skips the walk and crossfades into or out of the seat.
- **Mood buttons** under the seats (sleeping, working, needs you, celebrating, error) set the
  mood on all three seated characters at once, with the app's mood props (zzz, `!`, confetti, ✕).

### Phones (< 700px)

- No companion. The Buddy section shows all three seated, with the mood buttons.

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
4. `billing.js` targets still exist (`grep` the IDs it queries).
5. Every link in the nav and footer resolves to an existing file.
6. Buddy, checked in a real browser (Claude in Chrome or manual):
   - the companion appears, wanders, and shows a bubble within 20 s
   - clicking a bubble scrolls to the right section
   - scrolling into the Buddy section walks it into the empty seat; scrolling out walks it back to its corner
   - drag and `×` work
   - reduced motion and < 700px behave as specified
   - no console errors
