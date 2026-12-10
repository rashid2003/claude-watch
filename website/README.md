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
articles/       index.html (the list of guides) + one page per guide, e.g. claude-code-mac-mini.html
sitemap.xml     every indexable page (not 404), absolute https://swatch.lajward.dev/ URLs, lastmod
robots.txt      allows everything, and names the search and AI crawlers explicitly; points at the sitemap
llms.txt        llmstxt.org summary for AI assistants: what it is, facts, links to every page and guide
assets/         site.css · landing.js · buddy.js (+ buddy/ sprite sheets) · companion.js · companion-core.js · ui.js
                · icon-64.png / icon-180.png / icon-512.png (the real app icon) · shots/ · og.png (share image)
```

## Deploy (Cloudflare Pages)

```sh
npx wrangler pages deploy website --project-name sessionwatch
```

The site's domain is `https://swatch.lajward.dev/` (canonical links and `og:url` on every page). Live since 2026-12-10. The DMG is not in git: copy `website/` to a temp folder, put the notarized DMG at `downloads/SessionWatch.dmg`, and deploy that folder.

## Before launch

| Where | What |
|---|---|
| `download.html` (`#dmg-link`) | Each release: deploy the new notarized DMG as `/downloads/SessionWatch.dmg` and update the version, size and SHA-256 on the page. |
| `download.html` (`#iphone`) | `TODO(go-live)`: App Store URL and Apple's official badge, once the app is live. No badge before that. |
| `terms.html` (`#law`) | Governing law and venue: to be confirmed. |
| Pro | The site says Pro is an in-app subscription in the iPhone app, priced in the App Store. Make sure that is true at launch; never put a price on the site. |
| Version numbers | `0.9.0` is in `download.html` and `changelog.html` (and `softwareVersion` in the `SoftwareApplication` JSON-LD on `index.html` and `download.html`); there is no templating. |
| `sitemap.xml` | `lastmod` is 2026-12-07 everywhere; bump it for pages that change. |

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

## SEO and AEO

Every page carries a unique `<title>` (60 characters at most) and meta description (155 at most), a canonical
link (extensionless, e.g. `https://swatch.lajward.dev/docs`), `og:title/description/url/image`, `twitter:card`,
the icon-64 favicon and the icon-180 apple-touch-icon. `404.html` is `noindex` and has no canonical.

JSON-LD (in `<head>`):
- `index.html`: `Organization` (Lajward), `WebSite`, `SoftwareApplication`, `FAQPage`
- `download.html`: `SoftwareApplication` (`operatingSystem` "macOS 14, iOS 18", `DeveloperApplication`, no offers
  or prices until they are live)
- `support.html`: `FAQPage`
- each guide: `Article` + `BreadcrumbList`; `articles/index.html`: `BreadcrumbList`

The `FAQPage` blocks must match the visible FAQ word for word. **When you edit a FAQ, update its JSON-LD**:
`faqPage()` in `scripts/site-seo.mjs` builds the object from the page's `<details>` (`node -e` it, or copy the
text by hand). `scripts/site-seo.mjs` (run by `site-check.sh`) checks all of the above, that every block parses,
that `sitemap.xml` lists exactly the indexable pages, that `robots.txt` and `llms.txt` say what they must, and
that every local link in the guides resolves.

New page? Add it to `sitemap.xml` and `llms.txt`.

## Guides (`articles/`)

Each guide answers one question people search for. The rules:
- 700–1200 words, plain voice (see Copy rules). The first paragraph (`<p class="answer">`) answers the title's
  question in two or three sentences; the rest explains.
- Steps as an `<ol>`, real screenshots only (`<picture>` with the WebP source, width, height and alt), a short
  FAQ at the end (`<h2 id="faq">` then `<h3>` question + `<p>` answer, the answer's first sentence direct),
  "Last updated" with a `<time>`.
- Links to the relevant docs and download sections. Facts about Anthropic's plans come only from Anthropic's
  own pages, linked, and are described, never advice on getting around a limit.

To add one:
1. Copy an existing guide in `articles/` to `articles/<short-slug>.html`.
2. Change the `<title>`, description, canonical, `og:*`, the `Article` JSON-LD (`headline`, `description`,
   `dateModified`, `mainEntityOfPage`) and the last `BreadcrumbList` item. Keep URLs extensionless.
3. Write the body, then update the crumb, the "Last updated" date and the "More guides" line at the end of the
   other guides.
4. Add a card to `articles/index.html`, the URL to `sitemap.xml` and a line to `llms.txt`.
5. Run `scripts/site-check.sh`.

## The share image

`assets/og.png` (1200×630, under 200 KB) is what every `og:image` points at: the real app icon, the hero
headline and a crop of the real `ios-prompt` screenshot. Its source is `scripts/og.html`. To re-render:

```sh
"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new --hide-scrollbars \
  --force-device-scale-factor=1 --allow-file-access-from-files --window-size=1200,630 \
  --screenshot="$PWD/og-raw.png" "file://$PWD/scripts/og.html"
```

then reduce it to 256 colours (Pillow's `quantize`, or pngquant) to keep it small, and save it as
`website/assets/og.png`.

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
