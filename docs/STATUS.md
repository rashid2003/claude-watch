# Status

A snapshot of the whole product — code, business and open decisions. Update this file whenever a
workstream changes state. The per-feature engineering detail lives in [ROADMAP.md](ROADMAP.md).

Last updated: 2026-10-23.

## One-line summary

Session Watch is a macOS app plus an iPhone app that watches every Claude session on a Mac,
forecasts and survives usage limits, and lets you run those sessions from your phone. The product
works. It has never charged anyone, has no public website live, and has no users outside the author.

## What exists

| Piece | State | Where |
|---|---|---|
| Mac app (`ClaudeWatch.app`) | **Shipped, 0.4.7.** Notarized, installed via `install.sh`. | `Sources/ClaudeWatch`, `Sources/WatchCore` |
| Terminal CLI (`claude-watch`) | **Shipped.** Dashboard + ~12 subcommands. | `Sources/claude-watch` |
| iPhone app (Session Watch) | **TestFlight internal only.** Not on the App Store. | `iOS/ClaudeRemote.xcodeproj` |
| Widgets + Live Activity | **Shipped to TestFlight.** | `iOS/SessionWatchWidgets` |
| Relay (Cloudflare Worker) | **Live** at `relay.sessionwatch.lajward.co`. E2E encrypted, metrics code written but token not set. | `relay/` |
| Billing worker | **Rebuilt on D1, 52 tests passing, NOT deployed.** ed25519 licence tokens, activate/deactivate, processor behind an interface, new prices. Stripe price ids still placeholders. | `billing/` |
| Website | **Code complete on `feat/launch-website`, NOT deployed, NOT merged.** | `website/` |
| Licensing / entitlement checks in the apps | **Engine built, not wired.** `Sources/WatchCore/Licence/` (27 tests) does tokens, trial, grace and feature gates. No call site reads it yet — tasks 9–11 of the licensing plan. | `Sources/WatchCore/Licence/` |
| Admin panel | **Does not exist.** | — |
| Android app | **Does not exist.** | — |
| Windows agent | **Does not exist.** | — |
| Support for agents other than Claude | **Does not exist.** Claude desktop + Claude Code only. | — |

## The gap that matters

The billing worker can take money, the licence engine can decide what is allowed, and the website
can sell a plan — but **nothing joins them up yet**. No call site in the Mac or iPhone app asks
`licence.allows(…)`, so every feature is still free. Tasks 9–11 of
`docs/plans/2026-10-23-licensing.md` close it, and they touch files W2 did not own:
`WatchProtocol` (protocol bump to 3), `WatchBridge` (402), `ClaudeWatch` (the six gates and the
licence screen) and the iPhone app (upgrade cards).

Two hard blockers sit beneath that: **Q2**, which payment processor can take the money at all, and
`LicenceKeys.productionPublicKey` being deliberately empty until someone runs `npm run keygen` —
with no key nothing verifies and everyone falls back to trial then Free. Safe direction, but
licensing is inert until the key pair exists.

## Decisions taken (2026-10-23)

| # | Decision | Consequence |
|---|---|---|
| D1 | **Three tiers: Free, Pro, Team** — not "Mac free, iPhone paid". A 14-day full-feature trial starts on first launch. | The website's current "the mac app stays free either way" copy is wrong and must change. See [pricing](product/03-pricing-packaging.md). |
| D2 | **Licensing is enforced in both apps**, with a seat model designed in from the start so Team does not need a rewrite. | [W2](workstreams/W2-licensing.md) |
| D3 | **Admin panel is a full back-office**, not a thin ops page: users, licenses, codes, revenue, refunds, devices, relay health, support lookup, beta invites, analytics. | [W3](workstreams/W3-admin-panel.md) |
| D4 | **Nothing new ships on new platforms until billing, the admin panel and growth are working.** Android, Windows and other-agent support are documented and specced now, built later. | [workstreams/README.md](workstreams/README.md) |
| D5 | **Session Watch becomes its own brand**, published by Lajward. Target domain `sessionwatch.app`, with `*.sessionwatch.lajward.co` kept as the working infrastructure until the move. | [W1](workstreams/W1-website.md) |
| D6 | **The "nobody else auto-resumes" claim is retired.** Claude Code ships `autoContinueAtUsageLimit` on by default since v2.1.234. Verified against Anthropic's docs. The wedge is now stated as the gap: every chat, every account, weekly caps (reset >24 h out), chats whose process is gone, and unattended after the Mac sleeps. | [vision](product/01-vision-positioning.md), [competition](product/04-competitive-landscape.md), all of [W4](workstreams/W4-growth-advertising.md) |

## Open questions (need rashid)

| # | Question | Blocks |
|---|---|---|
| Q1 | `sessionwatch.app` **does not resolve** (checked 2026-10-23). Acquire it, or decide to launch on `sessionwatch.lajward.co` and move later. Every marketing asset currently links to it, so this blocks all of W4 phase 1. | W1 launch, W4 |
| Q2 | Which Stripe account takes the money — Lajward personal, or a company entity? Afghanistan-based accounts cannot open Stripe directly; this needs a resolution (Stripe Atlas, Paddle, Lemon Squeezy, or a company in a supported country). **This is the single hardest blocker on earning anything.** | W2, W1 |
| Q3 | Does the iPhone app go to the public App Store, or stay TestFlight-only and ship as a web app? Public listing needs the trademark question settled (the name "Session Watch" is already neutral — good) and a demo mode for review (exists). | W1, W4 |
| Q4 | Is this a solo product or does someone from the Hamagan team get assigned to it? | all |
| Q5 | Budget for paid advertising, if any. | W4 |
| Q8 | The existing Stripe webhook reads `current_period_end` off the subscription object; recent Stripe API versions moved it onto subscription *items*. Verify against the account's API version before go-live. One function to fix. | W2 go-live |
| Q6 | **Is the multi-account pitch safe to make?** Anthropic clearly prohibits account sharing and reselling; whether one person holding several personal accounts is permitted could not be established either way. Every marketing asset currently frames it as "your personal subscription + your work org", never as a way to get more usage, and forbids any combining-caps arithmetic. **This needs a deliberate decision, not an inherited default** — multi-account is now the single largest differentiator (see D6). | W1, W4, and the product's whole positioning |
| Q7 | r/macapps main-feed posting requires a developer portfolio with a real identity, LinkedIn and contact details, **and** a site carrying a Privacy Policy and Terms of Service. The ToS and privacy pages are already in W1's scope; the identity page is not. Build one? | W4 |

## Next five things, in order

1. **Resolve Q2** (how to take money at all). Everything commercial depends on it.
2. **W2 licensing**: entitlement check in the Mac app and the iPhone app, trial, offline grace.
3. **W1 website**: fix the pricing story, deploy to Cloudflare Pages, publish a real DMG release.
4. **W3 admin panel**: minimum viable — license lookup, code issuing, revenue, device health.
5. **W4 growth**: Show HN + Product Hunt launch with a real free tier and a real differentiator.
