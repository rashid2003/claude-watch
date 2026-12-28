# Session Watch relay

A Cloudflare Worker that lets the iPhone app reach the Mac without Tailscale. Both apps dial out to it, and it pairs them up. Design: [`docs/specs/2026-10-02-relay-design.md`](../docs/specs/2026-10-02-relay-design.md).

The relay is a dumb pipe:

- Every stream is end-to-end encrypted by the apps (X25519 + ChaCha20-Poly1305). The key is pinned through the pairing QR.
- The Worker sees only ciphertext, a random room id per Mac, and a hash of that Mac's secret.

Liveness and presence:

- Any socket may send the plain text frame `{"t":"ping"}`; the Durable Object's auto-response answers `{"t":"pong"}`
  without waking up. The Mac pings its control socket every 20 s; a phone may ping its stream (every 10 s) to check
  its leg to the relay cheaply. Tunnel frames are always binary, so both ends skip these text frames
  (`RelayPipe.isRelayControl`). Whether the Mac itself is there is checked inside the tunnel (wire protocol 5 `hb`).
- When the Mac's control socket closes (or the Mac says `away` before sleeping), every phone stream of its room is
  closed at once with 4404 and the offline reason (`src/presence.ts`), instead of each phone finding out from its own
  heartbeat.

## Deploy

```bash
npm install
npx wrangler login
npx wrangler deploy
curl https://relay.sessionwatch.lajward.co/health
```

The custom domain needs the `lajward.co` zone in the same Cloudflare account. Wrangler creates the DNS record and certificate.

## Develop

```bash
npx wrangler dev --port 8787 --ip 127.0.0.1
```

Then run the end-to-end tests from the repo root:

```bash
RELAY_URL=ws://127.0.0.1:8787 swift test --filter RelayLiveTests
```

## Metrics

The relay counts what it does, never what it carries: no payloads, room ids, secrets, stream ids or IPs.

- Counted: Mac connects and replacements, auth failures, streams opened / answered / closed, frames and ciphertext bytes each way, Mac → phone frame sizes as a histogram (`mac_to_phone_le_256` … `mac_to_phone_gt_64k`, `src/sizes.ts`), streams closed because their Mac left (`streams_closed_mac_gone`), and errors by kind (`err_mac_offline`, `err_rate_limited`, `err_too_many_streams`, `err_no_such_stream`, `err_stream_taken`, `err_attach_timeout`, `err_frame_too_large`, `err_mac_not_ready`, `err_socket_error`). Gauges: active Mac rooms and open streams.
- Each `MacRoom` adds to in-memory counters and sends them in one batch 5 s later (its alarm) to a single `RelayMetrics` Durable Object, so relaying a frame costs two additions. Counters are kept in total and per deployment (Worker version id, last 10). Best effort: a batch can be lost if a room is evicted before it flushes.
- Workers Analytics Engine wasn't used: reading it needs a Cloudflare API token and the SQL API, and it can't hold a gauge like active rooms.

Turn it on once with a secret (until then `/v1/metrics` answers 404):

```bash
npx wrangler secret put METRICS_TOKEN      # paste a long random value, e.g. from: openssl rand -hex 24
curl -H "Authorization: Bearer <token>" https://relay.sessionwatch.lajward.co/v1/metrics
```

Locally, put `METRICS_TOKEN=…` in `relay/.dev.vars` (gitignored), run `wrangler dev` on port 8788 and `npm run smoke:metrics`.

## Push

`POST /v1/push/<macId>` (the Mac's secret as the bearer) sends one push to one of the Mac's iPhones, so nobody who uses
Session Watch needs an Apple key. Design: [`docs/specs/2026-12-28-relay-push.md`](../docs/specs/2026-12-28-relay-push.md).

- The key is ours alone: a Worker secret, set once. The ids next to it are in `wrangler.toml`.

  ```bash
  npx wrangler secret put APNS_KEY < AuthKey_5P52YAPH6X.p8
  ```

  Until it is set the endpoint answers 503 and Macs say so.
- One Durable Object (`PushSigner`) signs Apple's provider token for the whole relay, renewed every 45 minutes.
- 180 pushes a minute per Mac. Nothing about a push is stored; only counters (`push_sent`, `push_refused`, `err_push_*`).
- Tests: `npm run test:push`, and `npm run smoke:push` against a fake Apple (add
  `THEN="swift test --package-path .. --filter RelayPushLiveTests"` to send the Mac app's own pushes through it).

## App manifest

`GET /app/v1/manifest.json` serves [`app/manifest.json`](app/manifest.json), bundled into the Worker at deploy
(`src/app.ts`): `Cache-Control: public, max-age=300`, an `ETag` and `304` for `If-None-Match`. The Mac and iPhone apps
read it at launch and every 6 h (iPhone: also when it comes to the foreground, at most hourly). Schema and rules:
`AppManifest` / `UpdatePolicy` in `Sources/WatchProtocol/AppManifest.swift`.

- `platforms.<mac|ios>.minimumVersion` (and optional `minimumBuild`, the iPhone `CFBundleVersion`): below it the
  app shows a blocking "Update required" screen. It only blocks when there is a usable link (`downloadURL` on the
  Mac, `storeURL` then `downloadURL` on the iPhone; https, `itms-apps://` or `itms-beta://`) and the minimum is not
  above `latestVersion`.
- `latestVersion` (+ optional `latestBuild`): a dismissible "update available" banner.
- `announcements`: cards `{id, title, summary, body (small markdown) or blocks, platforms, minVersion, maxVersion,
  startsAt, endsAt (ISO 8601), priority}`; tapping one opens it rendered in the app. Dismissed ids are remembered,
  so give a changed card a new `id`. Content only, never code (App Store 2.5.2).
- The apps fail open: a missing, unreachable or broken manifest never blocks; they keep the last good copy.

To change it: edit `app/manifest.json`, run `npm run test:app` and `swift test --filter AppManifestTests`, then
`npm run deploy`. Example announcement:

```json
{"id": "2026-12-relay-tier", "title": "Relay stays free", "summary": "What changes next year",
 "body": "# Relay stays free\n\nNothing changes for you.\n\n- point one\n- point two",
 "platforms": ["mac", "ios"], "startsAt": "2026-12-10T00:00:00Z", "endsAt": "2027-01-31T00:00:00Z", "priority": 1}
```

## Limits

- 32 streams per Mac.
- 60 phone connects a minute.
- 1 MiB frames.
- The Mac must answer a stream within 15 s.
- A second Mac connecting with the same room id and secret replaces the first (close code 4409). A Mac with a different secret is refused (4401).
