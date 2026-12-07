# Session Watch website

Static site: no build step, no framework, no npm.

```
index.html      hero (copy left; the real Chats window right, with the permission prompt its needs-you chat is
                waiting on over its corner) + follow, prompts, new chats + several Macs, privacy, the Mac app,
                Buddy, works with, faq, download
download.html   the Mac DMG (0.9.0), the iPhone app (coming to the App Store), install steps, requirements, checksum
docs.html       getting started, pairing, relay or Tailscale, the iPhone app, terminal sessions, desktop app,
                permissions, several Macs, troubleshooting, uninstall
support.html    contact, security reporting, subscriptions, faq
privacy.html    what is read, stored and sent (accurate to Mac 0.9.0 / iPhone 1.0)
terms.html      Mac licence, iPhone under Apple's standard EULA, subscriptions via Apple, acceptable use, trademarks
changelog.html  released Mac versions
404.html        root-relative paths (/assets/...), since the host serves it at any URL
articles/       guides (added separately)
assets/         site.css · landing.js · buddy.js (+ buddy/ sprite sheets) · companion.js · companion-core.js · ui.js
                · icon-64.png / icon-180.png / icon-512.png (the real app icon) · shots/ · og.png · og.svg
```

## Deploy (Cloudflare Pages)

```sh
npx wrangler pages deploy website --project-name sessionwatch
```

The site's domain is `https://swatch.lajward.dev/` (canonical links and `og:url` on every page). **Not deployed yet**.

## Before launch

| Where | What |
|---|---|
| `download.html` (`#dmg-link`) | Upload the notarized 0.9.0 DMG to `/downloads/SessionWatch.dmg`, and check the SHA-256 on the page against it. |
| `download.html` (`#iphone`) | `TODO(go-live)`: App Store URL and Apple's official badge, once the app is live. No badge before that. |
| `terms.html` (`#law`) | Governing law and venue: to be confirmed. |
| Pro | The site says Pro is an in-app subscription in the iPhone app, priced in the App Store. Make sure that is true at launch; never put a price on the site. |
| Version numbers | `0.9.0` is in `download.html` and `changelog.html`; there is no templating. |

## Copy rules

The rules are in `docs/superpowers/specs/2026-12-07-launch-site.md`: what the product actually does (claim
nothing else), the compliance rules and the voice. In short:
- The story is following and steering your coding-agent sessions from your iPhone. Usage figures are one modest
  line ("as your plan reports it"). Nothing about every account, cap resets, retry queues, moving chats or prices.
- Claude Code and the Claude desktop app are supported; Codex, Gemini CLI and Linux servers are "planned", never
  implied to work.
- Every footer carries the independence and trademark notice.
- `scripts/site-check.sh` enforces the banned phrases, the notice, canonical links and that no pricing or billing
  is left.

## Regenerating the OG image

`assets/og.svg` is the source; `assets/og.png` (1200×630) is what the meta tags point at. To
re-render after editing the SVG, screenshot it at exactly 1200×630 — e.g. put the SVG in an
`<img>` of that size in a scratch HTML file and run headless Chrome:

```sh
chrome --headless --hide-scrollbars --force-device-scale-factor=1 \
  --window-size=1200,630 --screenshot=og.png wrapper.html
```

## Design

Product-page look (spec: `docs/superpowers/specs/2026-12-05-landing-design-b.md`, mockup next to it):
dark plum/graphite with clay glows, SF Pro / system sans for text and the system monospace font
for code, white pill buttons, clay `#D97757` accent. No web fonts or CDNs: nothing is loaded from
another host. The brand mark is the real app icon (`assets/icon-*.png`, from the iPhone app's AppIcon).

The copy leads with the iPhone: follow, answer, start chats. Claude Code and the Claude desktop app are
supported today; Codex and Gemini CLI appear only as "planned". `scripts/site-check.sh` enforces that.

**Buddy** (`assets/buddy.js`) is the app's own art: `scripts/render-buddy/render.sh` renders
`BuddyView` (`Sources/WatchProtocol/BuddyArt.swift`) with SwiftUI into one lossless WebP strip per character
and mood (`assets/buddy/`, 200px frames, loop lengths in `frames.json`), and buddy.js plays them. Blobby,
Pixel and Bolt, five moods, plus walk (busy, faster), sit (a squash) and wave (celebrating) poses. Re-run the
script after any change to BuddyArt.swift; `Tests/website/buddy-poses.html?still` shows frame 0 of every
sheet next to `render-buddy compare`. Sheets load only when shown: an element with `data-buddy="pixel"
data-mood="error"` mounts itself after the page's `load` once it nears the screen, and the page's `<head>`
preloads only the visitor's busy sheet. On the landing page `assets/companion.js` (logic in
`assets/companion-core.js`, tests in `Tests/website/`) puts one of them, chosen at random per visit, at the
bottom of the screen:
- it wanders and shows the app's notifications, each linking to its feature
- it walks onto its stage when the Buddy section scrolls in, and back out when it leaves
- the Buddy section's picker swaps the character (saved for the visit), and its switches mirror the
  app's settings: on the screen, walks around, speech bubble
- phones (< 700px) get no companion

**Screens** are the app's own screenshots (`assets/shots/`, PNG + WebP). Never draw an app screen in HTML.

Check everything with `scripts/site-check.sh` (needs Node 22 and Google Chrome).
