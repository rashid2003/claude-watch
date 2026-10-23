# W2 — Licensing and entitlements

**Priority P0. This blocks everything commercial.** Today the billing worker can take money and
neither app asks whether anyone paid.

Owner: unassigned. Last updated: 2026-10-23.

## Goal

A Mac that knows what it is allowed to do, a phone that is told by the Mac, a 14-day trial that
needs no account, and a licence system whose data model already supports Team seats so the second
version is not a rewrite.

## Current state

| | |
|---|---|
| `billing/` worker | Code complete and unit tested. Stripe checkout, webhook with signature verification, discount codes, entitlements in KV keyed `ent:<email>`. **Not deployed, placeholder price ids.** |
| `GET /v1/license/:email` | Exists. Returns `{active, plan?, since?, expires?}`. **Unauthenticated — anyone who guesses an email can read its licence state.** Must be fixed before launch. |
| Mac app | No concept of a licence. |
| iPhone app | No concept of a licence. |
| Prices | `$4.99 / $39 / $99` in code; [pricing](../product/03-pricing-packaging.md) replaces them with `$6 / $48 / $119`. |

## Design

### Licence format

A signed token, not a server call on every launch. The Mac must work offline and on a plane.

```
licence.json  (in ~/Library/Application Support/claude-watch/)
{
  "token": "<base64url payload>.<base64url ed25519 signature>",
  "fetchedAt": "2026-10-23T09:00:00Z"
}
```

Payload:

```json
{
  "v": 1,
  "email": "someone@example.com",
  "plan": "pro_yearly",
  "seats": 1,
  "machines": 3,
  "issued": "2026-10-23T09:00:00Z",
  "expires": "2027-10-23T09:00:00Z",
  "grace": 1209600,
  "features": ["autoRetry", "multiAccount", "moveChats", "phoneControl", "systemActions"]
}
```

- Signed **ed25519** by the billing worker with a private key held only as a Worker secret. The
  public key is compiled into the Mac app. Verification is offline and cheap.
- `features` is an explicit list, not derived from `plan`, so a plan can be changed server-side
  without shipping a Mac build, and one-off grants (OSS maintainers, reviewers, friends) are easy.
- `machines` is a hint for the UI; actual enforcement is server-side on activation.
- Lifetime has no `expires`.

### Trial

- Starts on first launch, written to `licence.json` as `trialStart`, with a copy in the Keychain so
  a plain reinstall does not restart it. Do not try harder than that — see "Anti-piracy posture".
- 14 days of every Pro feature. No card, no email, no account, no network call.
- At day 11 and on the last day, one notification. After it ends: Free tier, one reminder a week,
  nothing modal, nothing that interrupts work.

### Refresh and grace

- The Mac re-fetches the licence once a day and on wake, with jitter.
- If the network or the billing worker is down, the last good licence stays valid for `grace`
  (14 days) past its `expires`. After that it drops to Free, never to broken.
- A subscription cancelled in Stripe takes effect at the end of the paid period, because `expires`
  already carries it.

### Activation and machine count

- `POST /v1/license/activate` with `{email, machineId, machineName}` → the signed token, or 409
  with the list of active machines when the limit is reached.
- `machineId` is a stable, non-identifying hash of the hardware UUID, salted per install. It is
  never shown to anyone but the owner, in the admin panel and in Settings.
- `POST /v1/license/deactivate` frees a slot. The Settings screen and the admin panel can both do it.

### Where it is enforced

Enforcement lives on the Mac, because the phone is just a client. See the table in
[pricing](../product/03-pricing-packaging.md#what-gets-enforced-where). New type:

```swift
// Sources/WatchCore/Licence/Licence.swift
public enum Feature { case autoRetry, multiAccount, moveChats, phoneControl, systemActions, agents }
public struct Licence { public func allows(_ f: Feature) -> Bool }
public enum LicenceState { case trial(daysLeft: Int), active(Plan), grace(daysLeft: Int), free }
```

`WatchBridge` returns **402** with `{error, feature, upgradeURL}` for a disallowed command; the
phone renders it as an upgrade card rather than an error. `Snapshot` gains a `licence` field
(protocol bump to 3) so the phone can grey out controls before they are pressed.

### Billing worker changes

| Change | Why |
|---|---|
| New prices and `price_…` ids | [pricing](../product/03-pricing-packaging.md) |
| ed25519 signing key + token issuing | offline verification |
| `POST /v1/license/activate` / `deactivate`, machine records | machine limits |
| Authenticate `GET /v1/license/:email` | it is an open leak today |
| Stripe Customer Portal link endpoint | so people can cancel and update cards without emailing rashid |
| `billing-test` Worker + test KV + Stripe test keys | never test a webhook against live customers |
| Email on purchase with the licence link | there is no transactional email at all today |
| Migrate KV → **D1** | the admin panel ([W3](W3-admin-panel.md)) needs queries and reports; KV cannot do them. Do it now, while there are zero customers. |

### Anti-piracy posture — deliberately mild

The audience is professional developers. Hostile DRM costs more in support and goodwill than it
saves. Signature verification, a machine count, and nothing else. No obfuscation, no phone-home
heartbeat, no kill switch. Someone determined will patch the binary; they were never going to pay.

## Open questions

| # | Question | Default if unanswered |
|---|---|---|
| Q2 | **Which payment processor?** Stripe needs a supported-country entity. Alternatives that act as merchant of record and handle VAT: **Paddle**, **Lemon Squeezy**, **Gumroad**. Paddle or Lemon Squeezy is probably the right answer regardless, because merchant of record removes EU VAT and US sales-tax work entirely. | Ship on **Lemon Squeezy** if Stripe is not available within a week; the worker's Stripe code is ~400 lines and swappable. |
| — | Licence by email magic-link, or a pasted key? | **Pasted key**, shown after checkout and emailed. Simplest, works offline, no auth stack. |
| — | Does the phone ever hold its own licence? | **No.** It learns from the Mac. Revisit only if a standalone phone product exists. |

## Next tasks

1. Resolve Q2. Nothing else here is worth doing before that answer.
2. Spec: `docs/specs/2026-mm-dd-licensing-design.md`, covering the token, trial, grace, activation and the 402 contract.
3. Billing worker: D1 migration, new prices, signing key, activate/deactivate, auth on licence read, test environment.
4. `WatchCore/Licence` with full unit tests: expiry, grace, clock going backwards, corrupt token, missing file, trial reinstall.
5. Enforcement at the six gates, each with a test.
6. Protocol bump to 3; `Snapshot.licence`; phone upgrade cards; Settings licence screen.
7. Transactional email: purchase receipt with key, trial-ending, payment-failed, subscription-cancelled.
8. End-to-end test against Stripe (or Lemon Squeezy) test mode: buy → webhook → entitlement → activate → feature unlocks.

## Done when

A person can buy a plan on the website, paste a key into Settings, and watch three accounts with
auto-retry on; a person who does not can watch one account forever; and both of those keep working
with no network for two weeks.
