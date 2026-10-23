# W1 — Website and launch

**Priority P0.** The site is written but not deployed, and the story it tells is now wrong.

Owner: unassigned. Last updated: 2026-10-23.
Branch: `feat/launch-website` (one commit, unmerged).

## Current state

`website/` is a static site — no build step, no framework — with `index.html`, `pricing.html`,
`thanks.html`, `privacy.html` and `assets/` (`site.css`, `billing.js`, `buddy.js`, `terminal.js`).

It is **good work**: it matches the app's identity (monospace, `#121212`, clay `#D97757`, lowercase
chrome, CLI glyphs), has an animated terminal hero, rebuilds the Buddy characters in SVG from
`BuddyArt.swift`, and has a working checkout flow with discount-code validation against the billing
worker.

Not done:

| | |
|---|---|
| Not deployed | `npx wrangler pages deploy website --project-name sessionwatch`, then attach the domain |
| Download button is dead | Points at a GitHub releases page with no release. No DMG is published anywhere. |
| TestFlight link is a placeholder | Points at the repo README |
| Homebrew cask | "coming soon" |
| Contact | `hello@lajward.dev` everywhere — confirm the mailbox exists and is read |
| **Pricing story is wrong** | The site says "the mac app stays free either way" and sells the iPhone app. Decision D1 replaced that with Free / Pro / Team and $6/$48/$119. |
| **Positioning is wrong** | The hero leads with "your claude sessions, everywhere" — phone access, which competitors give away free. It must lead with limits and multi-account. |

## What to change

### 1. The story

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

### 2. Pricing page

Three tiers with Free visible and real, a trial callout ("14 days of Pro, no card"), the discount
code box (already built), and an honest comparison row-by-row. Do not hide Free below the fold.

### 3. New pages needed

| Page | Why |
|---|---|
| `/download` | A real page: macOS requirements, the permissions the app will ask for and why, the install steps, the checksum. Not a bare button. |
| `/docs` | At minimum: install, permissions, pairing, retry modes, config reference, CLI reference, troubleshooting. Most of it can be lifted from `README.md`. A product that needs Accessibility and Automation permissions cannot launch without a page explaining why. |
| `/changelog` | Version history. Feeds the in-app update check and gives something to post. |
| `/privacy` | Exists. Must also be the App Store privacy URL. |
| `/terms` | Does not exist. Needed before taking money. |
| `/support` | Where to write, what to include, response expectation. See [W9](W9-support-and-ops.md). |

### 4. Technical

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

1. Deploy the site as-is to Cloudflare Pages to prove the pipeline, on the `lajward.co` subdomain, `noindex` until the copy is fixed.
2. Rewrite the hero, the feature order and `pricing.html` against [pricing](../product/03-pricing-packaging.md).
3. Publish a real DMG and wire the download button; add `/download`.
4. Write `/docs` from `README.md`, plus `/terms`, `/support`, `/changelog`.
5. Add the OG image and Cloudflare Web Analytics.
6. Remove `noindex`, submit the sitemap, then hand over to [W4](W4-growth-advertising.md).

## Done when

A stranger can land on the site, understand in ten seconds why this exists, download a working
signed app, read why it needs Accessibility, start a trial, and buy a plan.
