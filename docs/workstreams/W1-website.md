# W1 — Website and launch

**Priority P0.** The copy, the pricing story and the missing pages are done. The site still cannot
launch: no DMG is published, nothing enforces a licence, and it is not deployed.

Owner: W1 agent. Last updated: 2026-10-23.
Branch: `feat/website-launch-copy` (3 commits on top of `feat/launch-website`, unmerged).

## Current state

`website/` is a static site — no build step, no framework, no npm — with nine pages:

| Page | State |
|---|---|
| `index.html` | **Rewritten.** Hero leads with the limits gap: *"your agents hit the cap at 2am. all of them come back at 4."* Sections in the agreed order — limits → many accounts and moving chats → the Mac itself → the phone as a surface → privacy → Buddy — then a pricing teaser, the faq and a closing band. |
| `pricing.html` | **Rewritten** for Free / Pro / Team-later at $6 / $48 / $119, with the trial callout, a visible Free card and a row-by-row comparison table. |
| `download.html` | **New.** Requirements, every permission with what it buys and what breaks without it, install steps, checksum block, iphone and android tabs. |
| `docs.html` | **New.** Install, permissions, accounts, usage, retry modes, moving, health, pairing, using the phone, config reference, CLI reference, troubleshooting, uninstall. |
| `terms.html` | **New.** Includes the 14-day no-questions refund policy. |
| `support.html` | **New.** Where to write, what to include, where the logs are, what to expect. |
| `changelog.html` | **New.** Mac releases 0.4.0 → 0.4.7. |
| `privacy.html` | Updated: nav/footer, og tags, honest wording about the site's own (absent) analytics and what a purchase stores. |
| `thanks.html` | Updated: the licence is entered on the **Mac**, not the phone. |

Also done: an `og:image` on every page (`assets/og.png`, rendered from `assets/og.svg`), a favicon,
nav and footer links across all pages, shared tab/copy JS in `assets/ui.js`, and a 320 px pass.

**Two honesty passes were applied that were not in the original brief:**

1. **Nothing marked 🧪 in [the product spec](../product/02-product-spec.md) is advertised.** The
   old site sold lock-screen allow/deny, the live work panel, draft sync and the Live Activity
   offline states — all of which are on a test branch. It also called the iphone app an open
   beta; it is internal TestFlight only. All removed.
2. **The "nobody else auto-resumes" line is gone** (D6). The limits section now states what Claude
   Code's `autoContinueAtUsageLimit` does, links Anthropic's docs, and compares row by row where it
   stops: open session only, nothing more than 24 h out, a keypress after the Mac sleeps, no
   background or `-p` runs, gives up after re-arming twice, one account. It says outright that
   someone running a single open session should just use the built-in feature.

Multi-account is framed as *a personal subscription plus work orgs*, with no arithmetic about
combining caps, pending **Q6** in [STATUS](../STATUS.md).

Still not done:

| | |
|---|---|
| **Not deployed** | `npx wrangler pages deploy website --project-name sessionwatch`, then attach the domain. Needs rashid's Cloudflare login. |
| **Download button is still dead** | Points at a GitHub releases page with no release. `download.html` is laid out for a real URL and marks the link and the checksum as placeholders. |
| **Checksum is sixty-four zeros** | Labelled `placeholder` on the page. |
| **Governing law is unsettled** | `terms.html#law` says "to be confirmed" because it depends on Q2. |
| **Nothing enforces a licence** | The site sells Pro and advertises a 14-day trial; no build reads a licence yet (W2 tasks 9–11). Deploying the pricing page before that sells what is given away. |
| TestFlight link | No public link exists. The button says "how to get a build" and points at the repo README. |
| Homebrew cask | "coming soon" |
| `appcast.json` | Not written. There is no in-app update check to feed. |
| Analytics | None. If added: cookieless, named on `privacy.html` first, never in the apps. |
| Contact | `hello@lajward.dev` everywhere — confirm the mailbox exists and is read. `support.html` promises two business days. |

## What was asked for

Kept as the record of the brief. §1, §2 and §3 are **done**; §4 is partly done — see "Still not
done" above and "Next tasks" below. The one deviation: the hero's payoff line changed from
*"this one resumes them at 4"* to *"all of them come back at 4"*, because Claude Code resumes a
single open session by itself (D6), and the "capped account to a free one" framing was softened
to "the account it belongs in" pending Q6.

### 1. The story — done

Rewrite the hero and the feature order around the wedge
([vision](../product/01-vision-positioning.md), [competition](../product/04-competitive-landscape.md)):

- **Hero**: the 5-hour cap. Something like *"your agents hit the cap at 2am. this one resumes them
  at 4."* Keep the terminal animation but make it show a limit being hit, the forecast, and the
  auto-resume firing.
- **Then**: many accounts in one view, and moving a chat from a capped account to a free one.
- **Then**: the Mac itself — health, quit/kill/free-disk, auto-act.
- **Then**: the phone, framed as *the surface*, not the product.
- **Then**: privacy — local files, ciphertext-only relay, no account. This is a genuine
  differentiator against hosted competitors and should be a section, not a footnote.
- Buddy stays. It is charming, it is memorable, and it is the thing people will screenshot.

### 2. Pricing page — done

Three tiers with Free visible and real, a trial callout ("14 days of Pro, no card"), the discount
code box (already built), and an honest comparison row-by-row. Do not hide Free below the fold.

### 3. New pages needed — done

| Page | Why |
|---|---|
| `/download` | A real page: macOS requirements, the permissions the app will ask for and why, the install steps, the checksum. Not a bare button. |
| `/docs` | At minimum: install, permissions, pairing, retry modes, config reference, CLI reference, troubleshooting. Most of it can be lifted from `README.md`. A product that needs Accessibility and Automation permissions cannot launch without a page explaining why. |
| `/changelog` | Version history. Feeds the in-app update check and gives something to post. |
| `/privacy` | Exists. Must also be the App Store privacy URL. |
| `/terms` | Does not exist. Needed before taking money. |
| `/support` | Where to write, what to include, response expectation. See [W9](W9-support-and-ops.md). |

### 4. Technical — partly done (og image and the 320 px / contrast pass; the rest is blocked)

- **Publish the DMG.** Either a GitHub release per version, or Cloudflare R2 + a stable
  `/download/latest` redirect. Decide and wire the button.
- **`appcast.json`** on the site for the in-app update check
  ([build & release](../technical/03-build-release-deploy.md) lists this gap).
- **OG image** — there is `og:title` and `og:description` but no `og:image`. Every share looks
  blank. One rendered screenshot fixes it.
- **No analytics yet.** When adding some, use something cookieless and self-contained
  (Cloudflare Web Analytics is free and already in the stack). The no-tracking promise is about
  the *apps*, not the marketing site, but say so plainly on `/privacy`.
- **Accessibility and mobile**: check the terminal animation degrades, check contrast on
  `#D97757` over `#121212`, check it reads at 320 px.

## Open questions

| # | Question | Default |
|---|---|---|
| Q1 | Is `sessionwatch.app` available and who holds it? | Launch on `sessionwatch.lajward.co` and move later with redirects. Do not let the domain block the launch. |
| Q3 | Public App Store, or TestFlight-only? | **Public App Store.** The demo mode and review notes already exist; TestFlight-only caps the product at 100 internal / 10 000 external testers and looks unfinished. |

## Next tasks

1. **Deploy to Cloudflare Pages** on `sessionwatch.lajward.co` with `noindex`, to prove the
   pipeline. Needs rashid's login. (Q1: `sessionwatch.app` does not resolve — do not let it block.)
2. **Publish a real DMG** and swap the href on `download.html` (`id="dmg-link"`), then paste the
   real SHA-256 into `#checksum` and remove the placeholder badge.
3. **Settle governing law** in `terms.html#law` once Q2 picks the payment entity. Nothing may be
   sold before this.
4. **Wait for W2 tasks 9–11** before the pricing page goes public. Until a build reads a licence,
   every Pro feature is free and the trial does not exist.
5. **Answer Q6** (is the multi-account pitch safe to make?). The accounts section and the hero both
   lean on it; if the answer is no, the site needs another pass, not a word change.
6. Confirm `hello@lajward.dev` is a real, monitored mailbox.
7. Write `appcast.json` when the in-app update check exists
   ([build & release](../technical/03-build-release-deploy.md)).
8. Add Cloudflare Web Analytics, name it on `privacy.html`, remove `noindex`, submit the sitemap,
   then hand over to [W4](W4-growth-advertising.md).
9. Consider the developer-identity page r/macapps requires (Q7) — it is adjacent to `support.html`.

## Done when

A stranger can land on the site, understand in ten seconds why this exists, download a working
signed app, read why it needs Accessibility, start a trial, and buy a plan.
