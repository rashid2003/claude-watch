# Session Watch website

Static site: no build step, no framework, no npm.

```
index.html      hero + the six feature sections + pricing teaser + faq
pricing.html    free / pro / team-later, the comparison table, checkout
download.html   requirements, permissions and why, install steps, checksum, phones
docs.html       install, permissions, accounts, retry, moving, health, pairing, config, cli, troubleshooting
changelog.html  released Mac versions
support.html    where to write, what to include, what to expect
terms.html      terms + the 14-day refund policy
privacy.html    what is read, what is stored, what is never sent
thanks.html     post-checkout (noindex)
assets/         site.css · billing.js · terminal.js · buddy.js · ui.js · og.png · og.svg · icon.svg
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

Matches the app (iOS `Theme.swift`): monospace everything (JetBrains Mono standing in for SF Mono),
dark `#121212`, clay `#D97757`, status green/yellow/red, lowercase chrome, Claude CLI glyphs
(`· ✢ ✳ ✶ ✻ ✽`). The buddy in `assets/buddy.js` is rebuilt in SVG from
`Sources/WatchProtocol/BuddyArt.swift` — Blobby, Pixel and Bolt, five moods.

Two deliberate accessibility changes to the original palette, both in `assets/site.css`:

- `--dim` went 0.58 → 0.66 and `--faint` 0.32 → 0.50 alpha. At 0.32, small text was 2.6:1 on
  `#121212` and failed AA badly.
- Labels on clay (`.btn-primary`, `.tab.on`, `.price-card .flag`) are near-black `#140f0c`, not
  white. White on `#d97757` is 3.1:1; near-black is 6:1 and keeps the brand colour exact.

Every page is checked at 320 px. Wide tables live in `.table-scroll` and scroll sideways on their
own; the nav links scroll horizontally below 720 px instead of disappearing.
