# Environments, domains, accounts and secrets

An inventory, so nobody has to go hunting. **No secret values are in this file and none may ever
be added to it.** It records what exists and where it lives.

Last updated: 2026-10-23.

## Domains

| Host | Serves | State |
|---|---|---|
| `relay.sessionwatch.lajward.co` | Relay Worker | **live** |
| `billing.sessionwatch.lajward.co` | Billing Worker | not deployed |
| `sessionwatch.lajward.co` | Marketing site (Cloudflare Pages project `sessionwatch`) | not deployed |
| `sessionwatch.app` | Target public brand domain (D5) | not acquired — open question Q1 |
| `lajward.dev`, `lajward.co` | Publisher domains. `hello@lajward.dev` is the contact address used throughout the site. | existing |

Zone `lajward.co` is on Cloudflare; Wrangler creates Worker DNS records and certificates in it.

## Cloudflare

| Resource | Name | Notes |
|---|---|---|
| Worker | relay | + Durable Objects `MacRoom`, `RelayMetrics` |
| Worker | billing | + KV namespace `BILLING_KV` (id goes in `billing/wrangler.toml`) |
| Pages | `sessionwatch` | static site, no build step |

## Apple

| Thing | Value |
|---|---|
| Team | **6W5NJUTUCV** |
| iOS bundle id | `dev.lajward.SessionWatch` (SKU `session-watch`) |
| iOS widgets bundle | `dev.lajward.SessionWatch.…Widgets` |
| Mac bundle id | `dev.lajward.ClaudeWatch` — **should be renamed to match the brand before public launch** |
| Next variant bundle | `dev.lajward.SessionWatch.next` |
| Needed capabilities | Push Notifications on the App ID, plus an APNs auth key (`.p8`) |
| Notarization | Apple ID / app-specific password or notarytool keychain profile, used by `scripts/release-mac.sh` |

## Stripe — **not set up**

Needs: an account (see open question **Q2** in [STATUS.md](../STATUS.md) — this is the hardest
blocker), three prices, a webhook endpoint, and the ids placed in `billing/wrangler.toml`.

## Secrets

### Server side (Cloudflare, set with `wrangler secret put`)

| Secret | Worker | Purpose | State |
|---|---|---|---|
| `METRICS_TOKEN` | relay | Bearer token for `GET /v1/metrics`; until set the endpoint 404s | **not set** |
| `STRIPE_SECRET_KEY` | billing | `sk_live_…` / `sk_test_…` | not set |
| `STRIPE_WEBHOOK_SECRET` | billing | `whsec_…`, verified HMAC-SHA256 with 300 s tolerance | not set |
| `ADMIN_TOKEN` | billing | Bearer token for `/v1/admin/*` and licence lookup | not set |
| `BILLING_SIGNING_KEY` | billing | ed25519 private key that signs licence tokens. Generate with `npm run keygen`, which also prints the public key to paste into `LicenceKeys.swift`. **Until this exists no licence verifies and every install falls back to trial then Free.** | not set |

Local dev values go in `relay/.dev.vars` / `billing/.dev.vars` — both gitignored. Never commit one.

### On the user's Mac (Keychain, never in config.json)

| Item | Set with | Purpose |
|---|---|---|
| Per-profile CLI token | `claude-watch set-token <profile>` | headless `claude --resume` runs in CLI retry mode and phone replies. Obtained by running `claude setup-token` while signed in as that account. |
| APNs auth key | `claude-watch set-apns-key AuthKey_XXXX.p8 --key-id X --team-id Y` | push straight from the Mac to Apple |
| Device tokens | — | **not stored.** Only SHA-256 hashes, in `devices.json`, mode 600. |

### On the user's Mac (files, not secret but sensitive)

`~/Library/Application Support/claude-watch/`:

| File | Contents |
|---|---|
| `config.json` | settings; see the README for the full shape |
| `devices.json` | paired devices: hashed token, name, client version, last seen. Mode 600. |
| `remote-log.jsonl` | every remote action and every revoke |
| `moves/` | chat-move backups, used by undo |
| queue state, retry log, scan caches | engine state |
| *(planned)* `licence.json` | signed entitlement + trial start — see [W2](../workstreams/W2-licensing.md) |

## Environments

There is no staging. Today there are two environments:

| | Production | Next |
|---|---|---|
| Mac app | `dev.lajward.ClaudeWatch`, port 7433, data in `claude-watch` | `dev.lajward.SessionWatch.next`, port 7434, data in `claude-watch-next` |
| Relay | `relay.sessionwatch.lajward.co` | same worker, its own room |
| iPhone | TestFlight build | none — Simulator against Next in direct mode |
| Billing | not deployed; D1 database + `BILLING_SIGNING_KEY` still to create | a `billing-test` Worker with test keys and its own D1 is planned |

**Before taking real money, add a test environment for billing**: a second Worker (`billing-test`)
bound to Stripe test keys and its own KV namespace, so webhook and entitlement changes are never
tried against live customers. That is a task in [W2](../workstreams/W2-licensing.md).

## Operational access rashid must keep

- Cloudflare account (Workers, Pages, KV, DNS for `lajward.co`)
- Apple Developer account, team 6W5NJUTUCV, and App Store Connect
- Stripe account, once it exists
- The registrar for `lajward.co` / `lajward.dev` and, later, `sessionwatch.app`
- GitHub `rashid2003/claude-watch`
- `hello@lajward.dev` mailbox

None of these are documented anywhere else. If one is lost the product cannot ship updates.
