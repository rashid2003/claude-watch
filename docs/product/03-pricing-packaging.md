# Pricing and packaging

Decision D1/D2. Supersedes the current `website/pricing.html` copy and the `billing/` plan table.

Last updated: 2026-10-23.

## Principles

1. **A free tier is mandatory.** The direct competitors are free (see
   [competitive landscape](04-competitive-landscape.md)). No free tier means no trial, no word of
   mouth, no Show HN.
2. **Charge for the thing nobody else does**, not for the phone. The paid line is drawn at
   *automation and scale*: more than one account, auto-retry, moving chats, machine auto-act.
3. **Free has to be genuinely useful**, or it is a 14-day demo with extra steps. Someone on one
   account should be able to use Session Watch forever and recommend it.
4. **One purchase covers one person's machines**, not one machine. Developers have a laptop and a
   desktop; seat-counting per machine makes people feel cheated.

## Tiers

| | **Free** | **Pro** | **Team** (later) |
|---|---|---|---|
| Price | $0 | **$6/mo · $48/yr · $119 lifetime** | ~$10/user/mo, min 3 seats |
| Accounts watched | 1 account+org | unlimited | unlimited |
| Macs per licence | 1 | 3 | per seat |
| Usage, forecast, cap warnings | ✅ | ✅ | ✅ |
| Desktop notifications | ✅ | ✅ | ✅ |
| Terminal dashboard + CLI | ✅ | ✅ | ✅ |
| Buddy | ✅ | ✅ | ✅ |
| System health, read-only | ✅ | ✅ | ✅ |
| **Auto-retry after a limit reset** | notify-only (`off` mode) | ✅ all modes | ✅ |
| **Move chats between accounts/orgs** | ❌ | ✅ | ✅ |
| **iPhone app** (relay, push, approvals, Live Activity, widgets) | 1 paired device, read-only | ✅ full control, 5 devices | ✅ |
| **System auto-act + remote quit/kill/free-disk** | ❌ | ✅ | ✅ |
| Non-Claude agents (when shipped) | 1 agent | all | all |
| Shared view of several developers' machines | — | — | ✅ |
| Centrally issued licences, SSO-less admin | — | — | ✅ |
| Priority support | — | email | email, 1 business day |

**Trial:** 14 days of full Pro on first launch, no card, no email, no account. When it ends the app
drops to Free — it keeps working, it does not nag more than once a week.

### Why these numbers

- **$6/mo** rather than $4.99: the audience is professional developers who are already paying
  $20–$200/month to Anthropic. $4.99 signals a toy. $6/mo with a $48/yr (33 % off) anchor is the
  normal shape for an indie dev tool and leaves room for a launch discount.
- **$119 lifetime** rather than $99: lifetime should be ~2.5× the annual, and it should be
  slightly uncomfortable, because lifetime buyers are a liability on a product with server costs
  (relay, push). Cap lifetime sales at the launch cohort if volume ever becomes a problem.
- **Team** is designed in now ([W2](../workstreams/W2-licensing.md)) but not sold yet. Do not build
  the Team features until someone asks twice.

### Migration from what is in the code now

`billing/src/plans.ts` currently has `pro_monthly` $4.99, `pro_yearly` $39, `lifetime` $99, and
`website/pricing.html` says "the mac app stays free either way". Both change:

- New prices in Stripe, new `price_…` ids in `wrangler.toml`.
- Keep the plan ids (`pro_monthly`, `pro_yearly`, `lifetime`) — they are used by the website and
  the webhook. Add `team_monthly` later.
- The website's whole pricing story is rewritten ([W1](../workstreams/W1-website.md)).

## What gets enforced, where

| Gate | Enforced in | How it fails |
|---|---|---|
| More than 1 account watched | Mac app (`WatchModel`) | Extra accounts show greyed with "Pro" and no live data. |
| Retry mode other than `off` | Mac app (`RetryEngine`) | Mode picker is disabled; queue notifies only. |
| Chat moves | Mac app (`SessionMover`) + CLI | Command refuses with an upgrade line. |
| Phone write commands | `WatchBridge` (server side) | Any command other than read returns 402 with a reason the phone renders as an upgrade card. |
| Paired devices over the cap | `WatchBridge` pairing | Pairing refused with the count. |
| System actions + auto-act | `WatchCore/SystemActions` | Buttons disabled on both surfaces. |

**The Mac is the enforcement point, not the phone.** The phone is a client of the Mac; gating on
the phone alone would be bypassed by anyone who can write an HTTP client. See
[W2](../workstreams/W2-licensing.md) for the licence format, offline grace and the anti-piracy
posture (which is deliberately mild — this is an honest-developer product, not DRM).

## Discount codes

Already built in `billing/`: percent or fixed amount, restricted to plans, max redemptions, expiry,
soft delete, admin-issued. Use them for:

- `LAUNCH40` — 40 % off yearly and lifetime, 200 redemptions, launch week.
- Per-creator codes for YouTube/newsletter deals, so attribution is measurable
  ([W4](../workstreams/W4-growth-advertising.md)).
- Student/OSS maintainer codes, issued by hand from the admin panel.

## Things deliberately not done

- **No usage-based pricing.** The product's whole point is that you already pay Anthropic per token.
- **No App Store IAP.** Pro is bought on the website; the iPhone app unlocks because the *Mac* has a
  licence. The iPhone app sells nothing and mentions no price, which keeps it out of Apple's
  commerce rules and out of a 15–30 % cut. **Verify this reading against App Store guideline 3.1.3
  before submitting** — the "reader app"/companion-app distinction is the risk.
- **No seat counting per machine for Pro.** 3 Macs is generous on purpose.
- **No ads, no data sale, no telemetry on the Mac.** It would contradict the entire pitch.
