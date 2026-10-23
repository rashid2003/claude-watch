# W3 — Admin panel and back office

**Priority P1.** Decision D3: a full back office, not a thin ops page.

Owner: unassigned. Last updated: 2026-10-23.

## Goal

One private place where rashid can see the whole business and act on it: who the customers are,
what they paid, what is broken, who is asking for help, and whether any of the marketing works.

## Current state

Nothing exists. The only admin surface is four discount-code endpoints in `billing/` behind a
bearer token, driven by `curl`.

## Stack

Cloudflare-native, matching the rest of the system:

| Layer | Choice | Why |
|---|---|---|
| Data | **Cloudflare D1** (SQLite) | KV cannot answer "how much revenue last month" or "which licences expire this week". Migrate billing off KV **now**, while there are zero customers ([W2](W2-licensing.md)). |
| API | the existing **billing Worker**, with an `/v1/admin/*` surface | one deployment, one auth, no new infra |
| UI | **Vite + React SPA on Cloudflare Pages**, project `sessionwatch-admin`, at `admin.sessionwatch.…` | it is a data-dense internal tool; hand-written HTML would not survive |
| Auth | **Cloudflare Access** in front of the Pages project and the admin routes | real SSO-grade auth for free, no login code to write or get wrong. Keep `ADMIN_TOKEN` as a scripting fallback. |
| Charts | see the `dataviz` skill before writing any chart | consistency and accessibility |

Do not build a bespoke session/auth stack. Cloudflare Access on a private tool is the right answer
and it is zero code.

## Sections

### 1. Overview
MRR, ARR, active subscriptions by plan, trials running, trial→paid conversion, churn this month,
lifetime sales, refunds, revenue chart, new installs. One screen, nothing to click.

### 2. Customers
Search by email, licence key, machine id or Stripe id. Per customer: plan, status, since, expires,
machines activated (with names and last-seen, each deactivatable), payment history, discount code
used, support threads, notes. Actions: resend licence email, extend expiry by N days, grant a free
licence, deactivate a machine, refund, cancel.

### 3. Licences
Every licence, filterable by state (trial, active, grace, expired, revoked). Expiring-this-week
list. Issue a licence by hand (OSS maintainers, reviewers, press, friends) with a reason that is
recorded.

### 4. Discount codes
A UI over what `billing/` already does: create, list with redemption counts, detail, soft delete.
Plus **per-code attribution** — which code came from which campaign, and the revenue it produced.
This is how [W4](W4-growth-advertising.md) measures a YouTube or newsletter deal.

### 5. Relay health
Read `GET /v1/metrics` from the relay Worker: active Mac rooms, open streams, streams
opened/answered/closed, frames and bytes each way, errors by kind, auth failures — in total and
per deployment. Charted over time (the Worker only keeps counters, so the admin panel stores
snapshots in D1 on a cron). This is the only honest signal of how many people actually use the
product, since there is no telemetry in the apps.

### 6. Support
Inbox-lite over the support address: thread list, status, assignment, canned replies, a link from
each thread to the customer record. See [W9](W9-support-and-ops.md). If this grows past a few
threads a week, move to a real helpdesk rather than building one.

### 7. Releases
Current Mac and iOS versions, what `appcast.json` serves, the version spread across paired devices
(the Mac already reports `Device.client` per phone, and the bridge could report its own version on
licence refresh — **decide deliberately whether to collect that**, it is the first real telemetry
and it contradicts nothing only if it is coarse and documented).

### 8. Growth
Site traffic from Cloudflare Web Analytics, downloads per version, trials started, trial→paid by
source, and the campaign table from §4.

## Privacy line

The admin panel sees **billing data and coarse service health**. It must never see a chat, a
transcript, a file path, a project name, a repository, an IP address or a relay payload. The relay
is incapable of providing them; keep it that way. Write this rule into the panel's own README so a
future agent does not "improve" the metrics endpoint.

## Open questions

| Question | Default |
|---|---|
| Build support inside the panel, or use a helpdesk? | Start with a **mailbox + the customer lookup in §2**; build §6 only if volume demands it. |
| Collect Mac app version from licence refresh? | **Yes, version only**, no machine details beyond the existing machine id, documented on `/privacy`. |

## Next tasks

1. Wait for [W2](W2-licensing.md)'s D1 schema — build against it, do not invent a second one.
2. Spec: `docs/specs/2026-mm-dd-admin-panel-design.md` with the schema, routes and screens.
3. Scaffold `admin/` (Vite + React), Pages project, Cloudflare Access policy.
4. Ship §2 Customers and §4 Discount codes first — they are what is needed on day one of selling.
5. Then §1 Overview and §5 Relay health.
6. §3, §6, §7, §8 after launch, driven by what actually hurts.

## Done when

Rashid can answer "how many paying customers do I have, how much did I make this month, and is
anyone's relay broken" in under a minute, without `curl` and without the Stripe dashboard.
