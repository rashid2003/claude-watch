# Session Watch website

Static site: no build step, no framework, no npm.

```
index.html      hero (copy left; the real overview window right, with the cap-reset card over its
                corner) + the six feature sections (copy beside shot, alternating) + pricing teaser + faq
pricing.html    free / pro / team-later, the comparison table, checkout
download.html   requirements, permissions and why, install steps, checksum, phones
docs.html       install, permissions, accounts, retry, moving, health, pairing, config, cli, troubleshooting
changelog.html  released Mac versions
support.html    where to write, what to include, what to expect
terms.html      terms + the 14-day refund policy
privacy.html    what is read, what is stored, what is never sent
thanks.html     post-checkout (noindex)
assets/         site.css · landing.js · billing.js · buddy.js (+ buddy/ sprite sheets) · companion.js · companion-core.js · ui.js · og.png · og.svg · icon.svg
                (terminal.js: the old hero animation, no longer loaded by any page)
```

## Deploy (Cloudflare Pages)

```sh
npx wrangler pages deploy website --project-name sessionwatch
```

Then add the custom domain `sessionwatch.lajward.co` to the Pages project (the `lajward.co` zone is
already on Cloudflare). **Not deployed yet** — that needs rashid's Cloudflare login.

## Wiring

- **Billing API**: `assets/billing.js` talks to `https://billing.sessionwatch.lajward.co` (the worker
  in `../billing/`). Override with `window.SW_CONFIG = { BILLING_API: "..." }` before the script tag.
- Prices on `index.html` and `pricing.html` come from `GET /v1/plans` at runtime. The constants in
  `billing.js` are only the fallback shown before that answers; they are $6 / $48 / $119 and must
  stay in step with `billing/src/plans.ts` and the Stripe prices.
- Plan ids are unchanged: `pro_monthly`, `pro_yearly`, `lifetime`.
- The billing worker's `SITE_ORIGIN` must be this site's origin — checkout returns to `/thanks` and
  `/pricing` (Pages serves `thanks.html` at `/thanks`).

## Placeholders to fill before launch

| Where | What | Status |
|---|---|---|
| `download.html` (`id="dmg-link"`) | **The Mac download is dead.** It still points at `github.com/rashid2003/claude-watch/releases/latest`, which has no release on it. Publish `SessionWatch-<version>.dmg` and swap this href for the real URL. The page is otherwise ready: version string, size, requirements and install steps are all in place. | **blocker** |
| `download.html` (`#checksum`) | The SHA-256 is sixty-four zeros and is labelled `placeholder` in the page. Replace it with `shasum -a 256` of the published DMG and drop the badge. | **blocker** |
| `terms.html` (`#law`) | Governing law is marked `to be confirmed` because it depends on which entity takes payment (STATUS Q2). Must be settled before any money is taken. | **blocker** |
| `download.html` (`id="testflight-link"`) | No public TestFlight link exists; the button says "how to get a build" and points at the repo README. The page states plainly that the iphone app is internal-only. | honest today |
| Homebrew cask | Shown as "coming soon". | fine |
| `hello@lajward.dev` | Used on every page. Confirm the mailbox exists and is read before launch — `support.html` promises a reply in two business days. | check |
| Version numbers | `0.4.7` is written into `download.html` (twice, plus the checksum command) and `changelog.html`. There is no templating; grep for the version when releasing. | manual |
| `og:url` / canonical domain | Every page uses `https://sessionwatch.lajward.co/...`. If the site launches on `sessionwatch.app`, grep for `sessionwatch.lajward.co` in `*.html` and in `assets/og.svg`. | manual |

## Copy rules

- **Do not claim anything the product does not do.** `docs/product/02-product-spec.md` is the
  inventory; items marked 🧪 are on a test branch and must not appear on the site. Nothing in the
  current copy advertises a 🧪 feature.
- **Do not say we are the only ones who auto-resume.** Claude Code ships
  `autoContinueAtUsageLimit`, on by default since v2.1.234. The site says what it does, then where
  it stops (open session only, nothing beyond 24 h, keypress after sleep, no background/`-p` runs,
  gives up after twice, one account) — see the comparison table in `index.html#limits` and
  `docs/product/04-competitive-landscape.md`.
- **Multi-account is framed as "a personal subscription plus work orgs", never as a way to get more
  usage.** No arithmetic about combining caps anywhere, and chat moves are described as putting a
  chat in the account it belongs in. This matches the marketing assets and keeps the site on the
  safe side of STATUS Q6, which is still open.
- The iphone app is **internal TestFlight only**. Nothing may call it an open beta.
- Licensing is **not enforced in any build yet**. The site sells Pro and advertises the 14-day
  trial, both of which depend on [W2](../docs/workstreams/W2-licensing.md) shipping first.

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
another host except the billing API.

The copy is agent-first: Claude Code and the Claude desktop app are supported today; Codex, Gemini CLI and
Cursor appear only as "coming soon" (hero agent row) and "on the roadmap" (FAQ). `scripts/site-check.sh`
enforces that.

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
