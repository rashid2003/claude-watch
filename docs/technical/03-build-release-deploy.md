# Build, release and deploy

Every shipping path in one place. Last updated: 2026-10-23.

## Local development

```bash
swift build && swift test          # Mac app + core + bridge + protocol
swift run claude-watch status      # one-shot, no UI
./install.sh                       # builds ~/Applications/ClaudeWatch.app + ~/.local/bin/claude-watch, launches it

cd relay   && npm install && npm test
cd billing && npm install && npm test
```

iPhone: open `iOS/ClaudeRemote.xcodeproj`, set the team under Signing & Capabilities, run. In the
Simulator pair with `127.0.0.1:7433` in **direct** mode — relay does not work in the Simulator
(the in-app `NWListener` never accepts: `SO_NECP_LISTENUUID failed`). Debug builds can be paired
non-interactively with `SIMCTL_CHILD_SW_PAIR='<QR JSON>'`.

## The `next` channel

```bash
VARIANT=next scripts/release-mac.sh
```

Builds **Session Watch Next** alongside the installed app: bundle `dev.lajward.SessionWatch.next`,
data in `claude-watch-next`, port 7434, its own relay room. It shares the engine lock, skips
Keychain reads and the login item, and never writes `scripts/MAC_VERSION`. Accessibility is a
separate permission for it (its own bundle id). Mac-only — there is no iPhone Next app.

Worktree: `~/Development/claude-watch-next` on branch `next`.

## Mac release

```bash
scripts/release-mac.sh                 # bumps the patch
BUMP=minor scripts/release-mac.sh      # or BUMP=major|none, or VERSION=x.y.z
DRY_RUN=1 scripts/release-mac.sh       # prints the version and stops
```

- `scripts/MAC_VERSION` holds the last released version (0.4.7 today). It is written **only after
  notarization succeeds**, and never for `VARIANT=next`.
- The script makes no commits and no tags. **Commit `scripts/MAC_VERSION` yourself** afterwards,
  with the message `Release the Mac app as x.y.z`.
- Entitlements: `scripts/ClaudeWatch.entitlements`. Icon: `scripts/AppIcon.icns`.
- Output is a notarized `SessionWatch-<version>.dmg`.

**Missing and needed before launch:** the DMG is not published anywhere. The website's download
button points at a GitHub releases page that has no release on it. Either publish a GitHub release
per version or upload the DMG to R2 and serve it from the site. There is also **no Sparkle or
in-app update mechanism** — every user would have to re-download by hand. This is a launch blocker
in its own right; see [W1](../workstreams/W1-website.md).

## iPhone release

```bash
iOS/scripts/release.sh            # archive, export, upload to App Store Connect
iOS/scripts/release.sh --archive  # archive only
```

- Team **6W5NJUTUCV**, bundle `dev.lajward.SessionWatch`, SKU `session-watch`.
- Signs in through Xcode's account, or an App Store Connect API key via `ASC_KEY_PATH`,
  `ASC_KEY_ID`, `ASC_ISSUER_ID`.
- Export options: `iOS/scripts/ExportOptions-AppStore.plist`.
- Internal TestFlight (up to 100 people) needs no review. External needs Beta App Review.
- App Store listing material, review notes and demo-mode instructions:
  [`iOS/AppStore/listing.md`](../../iOS/AppStore/listing.md). Screenshots are taken in the
  iPhone 16 Pro Max simulator with `-demo`.
- Push needs the App ID `dev.lajward.SessionWatch` with Push Notifications and an APNs `.p8` key,
  installed on the Mac with `claude-watch set-apns-key AuthKey_XXXX.p8 --key-id X --team-id Y`.

## Relay deploy

```bash
cd relay
npm install
npx wrangler login
npx wrangler deploy
curl https://relay.sessionwatch.lajward.co/health
```

The custom domain needs the `lajward.co` zone in the same Cloudflare account; Wrangler creates the
DNS record and certificate. Local dev: `npx wrangler dev --port 8787 --ip 127.0.0.1`, then
`RELAY_URL=ws://127.0.0.1:8787 swift test --filter RelayLiveTests` from the repo root.

Metrics are off until the secret is set:

```bash
npx wrangler secret put METRICS_TOKEN          # openssl rand -hex 24
curl -H "Authorization: Bearer <token>" https://relay.sessionwatch.lajward.co/v1/metrics
```

## Billing deploy — **not done yet**

```bash
cd billing
wrangler kv namespace create BILLING_KV        # put the id in wrangler.toml
# create the Stripe prices, put the price_… ids in [vars] (see product/03-pricing-packaging.md for the new numbers)
wrangler secret put STRIPE_SECRET_KEY
wrangler secret put STRIPE_WEBHOOK_SECRET
wrangler secret put ADMIN_TOKEN
npm test && npm run deploy
```

Then add a Stripe webhook for `https://billing.sessionwatch.lajward.co/v1/webhook/stripe` with
`checkout.session.completed`, `customer.subscription.updated`, `customer.subscription.deleted`.

Missing price ids fall back to `price_PLACEHOLDER_*`, which Stripe rejects — deliberately loud.

## Website deploy — **not done yet**

```bash
npx wrangler pages deploy website --project-name sessionwatch
```

Then add the custom domain in the Pages project. `assets/billing.js` points at
`https://billing.sessionwatch.lajward.co`; override with
`window.SW_CONFIG = { BILLING_API: "…" }` before the script tag. The billing worker's
`SITE_ORIGIN` must equal the site's origin, because checkout returns to `/thanks` and `/pricing`.

## Release checklist (until there is CI)

- [ ] `swift test` green; `npm test` green in `relay/` and `billing/`
- [ ] Feature merged to `next` and run in Session Watch Next for at least a day
- [ ] Protocol change? `WireProtocol.current` bumped, old phone and old Mac both still work
- [ ] Merged to `main`
- [ ] `scripts/release-mac.sh`, then commit `scripts/MAC_VERSION`
- [ ] DMG published where the website's download button points
- [ ] `iOS/scripts/release.sh`, build processed in TestFlight
- [ ] `docs/ROADMAP.md` and `docs/STATUS.md` updated
- [ ] Release notes written (the `usystems-pm:pm-release-notes` skill does this from merged PRs)

## Gaps worth fixing

| Gap | Why it matters |
|---|---|
| No CI | Nothing runs `swift test` except a human. A GitHub Actions macOS runner on every PR is a half-day of work. |
| No in-app updater | Users would be stuck on whatever they downloaded. Sparkle, or a version check against a JSON file on the site plus a "download the update" link. |
| No crash reporting | By design (no telemetry on the Mac), but it means a crash is invisible. Consider an opt-in, off by default, that uploads nothing without a click. |
| DMG not published | The download button is dead. |
| No uninstaller | `install.sh` has no counterpart. |
