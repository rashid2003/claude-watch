# Working in this repo as an agent

Read this before touching anything. It is short on purpose.

## The shape of the repo

| Path | What | Language |
|---|---|---|
| `Sources/WatchCore` | Readers, forecaster, retry engine, process scanning, system health, moves, terminal injection. All the logic. | Swift (SwiftPM, macOS 14) |
| `Sources/WatchProtocol` | Wire types shared with the iPhone. Changing these is a protocol change — see below. | Swift |
| `Sources/WatchBridge` | HTTP + WebSocket server, pairing, auth, prompt broker, push sender, relay client. | Swift |
| `Sources/ClaudeWatch` | The Mac app (SwiftUI): main window, menu bar, settings, Buddy. | Swift |
| `Sources/claude-watch` | The terminal dashboard and CLI. | Swift |
| `Tests/` | XCTest. `swift test` must pass before anything merges. | Swift |
| `iOS/` | The iPhone app, widgets, Live Activity, release script, App Store material. | Swift (Xcode 16, iOS 18) |
| `relay/` | Cloudflare Worker + Durable Objects. The E2E-encrypted pipe between phone and Mac. | TypeScript |
| `billing/` | Cloudflare Worker + D1. Checkout, webhooks, discount codes, entitlements, ed25519 licence tokens. The payment processor is behind an interface. | TypeScript |
| `website/` | Static marketing site. No build step, no framework. | HTML/CSS/JS |
| `scripts/` | Mac release and notarization. | bash |
| `docs/` | This. | Markdown |

## Rules

1. **Never work on `main`.** Branch `feat/<thing>`, merge to `next`, test in Session Watch Next,
   then merge to `main` and release. See [ROADMAP.md](ROADMAP.md) § How work lands.
2. **One workstream per agent.** The files in `docs/workstreams/` are drawn so that two agents on
   two different workstreams rarely touch the same file. Check the "Touches" section of your
   workstream file before starting; if it collides with another running workstream, say so first.
3. **Write the spec and the plan before the code.** Dated files in `docs/specs/` and `docs/plans/`.
   Follow the existing format — look at `docs/specs/2026-10-08-system-health-design.md` and
   `docs/plans/2026-10-08-system-health.md`.
4. **Tests are not optional.** `swift build && swift test` for Swift; `npm test` in `relay/` and
   `billing/`. New logic in `WatchCore` or `WatchProtocol` gets a unit test. UI does not.
5. **Protocol changes bump the version.** Anything added to `Sources/WatchProtocol` that the phone
   must understand means `WireProtocol.current` in `Versions.swift` goes up, and both the old phone
   and the old Mac must keep working (the mismatch banner, never a block).
6. **Nothing leaves the Mac.** The product's promise is that Session Watch reads local files and
   sends nothing anywhere. The relay carries ciphertext only. Do not add analytics, crash
   reporting or telemetry to the Mac or iPhone apps without an explicit decision recorded in
   [STATUS.md](STATUS.md). Server-side counters in the relay and billing workers are fine if they
   hold no payloads, ids, keys or IPs.
7. **Do not invent product decisions.** If your workstream hits something that is not written down,
   add it to "Open questions" in your workstream file and in `STATUS.md`, pick the option you would
   defend, say so clearly, and keep going.

## Isolation

Long parallel work uses git worktrees (`superpowers:using-git-worktrees`). Existing worktrees live
under `.claude/worktrees/`. The `next` channel has a permanent one at `~/Development/claude-watch-next`.

Two Session Watch builds can run side by side: the installed app, and **Session Watch Next**
(`VARIANT=next scripts/release-mac.sh`) with bundle id `dev.lajward.SessionWatch.next`, data in
`claude-watch-next`, port **7434**, and its own relay room. Next is Mac-only; the phone side is
tested against it in the iPhone Simulator in **direct** mode (relay does not work in the Simulator).

## Writing style for this product

The app's voice is lowercase, terse and plain. "3 chats waiting on you", not "You have 3 pending
items requiring attention". No exclamation marks. No marketing adjectives in the UI. Error text
says what happened and what to do. Match the existing strings before writing new ones.

## What already works that you should not rebuild

Before adding anything, check whether `WatchCore` already does it. It already has: profile
discovery across Claude config dirs, transcript tailing and caching, running-process scanning,
usage extrapolation, cap forecasting, a retry queue with attempt accounting, chat moving with
backup/undo, desktop UI automation, headless CLI runs with per-profile Keychain tokens, terminal
tab injection for iTerm2/Terminal/tmux, prompt detection from transcripts, an MCP permission-prompt
tool, system probes, process trees, and a disk cleaner.
