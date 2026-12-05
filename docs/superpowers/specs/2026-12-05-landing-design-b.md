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
