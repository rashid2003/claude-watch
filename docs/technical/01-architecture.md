# Architecture

Last updated: 2026-10-23. Mac 0.4.7, wire protocol 2.

## The whole system

```
┌──────────────────────── the user's Mac ────────────────────────┐
│                                                                │
│  Claude desktop profiles        Claude Code terminal dirs      │
│  ~/Library/.../Claude           ~/.claude, ~/.claude-*         │
│  ~/Claude-Profiles/*            (CLAUDE_CONFIG_DIR)            │
│        │  reads only                    │  reads only          │
│        ▼                                ▼                      │
│  ┌──────────────────────────────────────────────────────┐      │
│  │  WatchCore — readers · forecaster · retry engine ·    │      │
│  │  process scan · system probes · movers · injectors    │      │
│  └───────┬──────────────────┬───────────────────┬────────┘      │
│          │                  │                   │               │
│   ┌──────▼─────┐   ┌────────▼────────┐   ┌──────▼──────┐        │
│   │ClaudeWatch │   │  claude-watch   │   │ WatchBridge │        │
│   │ (Mac app)  │   │  (terminal UI)  │   │ HTTP + WS   │        │
│   └────────────┘   └─────────────────┘   └──┬───────┬──┘        │
│                                              │       │          │
│                              127.0.0.1 /     │       │ outbound │
│                              Tailscale :7433 │       │ wss      │
└──────────────────────────────────────────────┼───────┼──────────┘
                                               │       │
                 ┌─────────────────────────────┘       │
                 │                                     ▼
                 │                    ┌──────────────────────────────┐
                 │                    │ relay.sessionwatch.…         │
                 │                    │ CF Worker + Durable Objects  │
                 │                    │ ciphertext only, no state    │
                 │                    └──────────────┬───────────────┘
                 │                                   │
        ┌────────▼───────────────────────────────────▼────────┐
        │              iPhone — Session Watch                 │
        │  SwiftUI app · widgets · Live Activity · Face ID    │
        └─────────────────────────────────────────────────────┘

        ┌──────────────────┐        ┌──────────────────────────┐
        │ website (static) │ ─────► │ billing.sessionwatch.…   │ ──► Stripe
        │ Cloudflare Pages │        │ CF Worker + KV           │
        └──────────────────┘        └──────────────────────────┘
                                       (not yet connected to either app)
```

## Modules

### `Sources/WatchCore` — the engine

All logic, no UI, no network server. Testable in isolation; this is where almost all new behaviour
should go.

| File | Responsibility |
|---|---|
| `ProfileDiscovery` | Finds desktop profiles and terminal config dirs; names them. |
| `Readers` | Reads Claude's own files: chat lists, usage history, `.claude.json`. |
| `TranscriptScanner`, `TranscriptHistory`, `ChatFeed` | Tails and caches `*.jsonl` transcripts; turns them into messages. |
| `ProcessScan`, `ProcessTree` | Which `claude` processes run, under which profile, owning which session. |
| `Forecaster` | 5-hour and weekly usage, extrapolation, time-to-cap. |
| `RetryEngine` | The queue, attempt accounting, verification against the transcript. |
| `Executors`, `Runners`, `HeadlessRunner` | Running a retry or a reply: UI mode, CLI mode, headless `claude -p`. |
| `DesktopActions`, `WindowControl`, `DesktopDraft` | Accessibility + AppleScript against Claude windows. |
| `TerminalSessions`, `TerminalInjector` | Finds a chat's live terminal and types into iTerm2 / Terminal / tmux. |
| `PromptDetector`, `PromptHook`, `PromptTool` | Finds unanswered permission prompts; the MCP `--permission-prompt-tool` server. |
| `Moves`, `SessionMover` | Moving a chat between windows/orgs, with backup and undo. |
| `SystemProbe`, `SystemWatch`, `HealthRules`, `SystemActions`, `DiskCleaner` | Machine health and actions. |
| `WorkTracker` | What a chat is doing right now: tool calls, subagents, background shells. |
| `Monitor` | The poll loop that drives everything (`pollSeconds`, default 15). |
| `Config` | `~/Library/Application Support/claude-watch/config.json`. |
| `WorkspaceTrust` | Guards starting new chats in untrusted folders. |

### `Sources/WatchProtocol` — the contract

Every type the phone and the Mac both know: `Snapshot`, `Wire`, `LiveWork`, `LiveLimits`,
`SystemHealth`, `Drafts`, `BuddyState`, `BuddyArt`, `RelayCrypto`, `RelayPipe`, `Versions`.

**Changing anything here is a protocol change.** `WireProtocol.current` (2 today) goes up, both
directions degrade gracefully, and the mismatch banner is shown — never a hard block. Rules in
`Versions.swift`.

### `Sources/WatchBridge` — the server

HTTP + WebSocket on 7433 (7434 for Next). `Server`, `HTTP`, `WebSocket` for transport; `Auth` for
pairing and tokens; `Jobs` for long-running commands; `PromptBroker` for routing permission prompts
to the phone; `ReplyQueue` for replies queued during a turn; `DraftBook` for draft sync;
`LiveActivity` + `Pusher` for APNs; `Relay` for the outbound relay client.

Binds only to `127.0.0.1` and Tailscale addresses; non-tailnet peers are dropped before any HTTP is
parsed; `requireTailnetOwner` checks `tailscale whois`.

### `Sources/ClaudeWatch` — the Mac app

SwiftUI. `App` (lifecycle, menu bar, Dock), `MainWindow` (Overview / Chats / iPhone / Settings),
`ChatsWindow`, `PairingWindow`, `SettingsView`, `SystemPanel`, `BridgeController`, and `Buddy/`.

### `Sources/claude-watch` — the terminal UI

One file, `main.swift`. Live dashboard plus the subcommands.

### `iOS/` — the phone

`ClaudeRemote/` is the app (the directory name predates the rename to Session Watch).
`RemoteClient` + `RelayProxy` for transport, `RemoteStore` for state, `MessageCache` /
`SnapshotCache` / `LocalDrafts` for offline, `AppLock` for Face ID, `Views/` for the screens.
`SessionWatchWidgets/` holds widgets and the Live Activity; `Shared/LimitsActivity.swift` is shared
between app and widget.

### `relay/` — the pipe

Cloudflare Worker. One `MacRoom` Durable Object per Mac, plus a `RelayMetrics` DO. The Worker never
sees plaintext: a random room id, a hash of the Mac's secret, and ciphertext. Limits: 32 streams
per Mac, 60 phone connects/min, 1 MiB frames, 15 s to answer a stream. A second Mac with the same
room id and secret replaces the first (4409); a different secret is refused (4401).

### `billing/` — money

Cloudflare Worker + **D1** (migrated off KV, 2026-10-23). Tables: `customers`, `licences`, `seats`,
`machines`, `codes`, `redemptions`, `events`. The payment processor sits behind a
`PaymentProcessor` interface (`src/processors/`) with Stripe as the only implementation, so Q2 can
be answered without rewriting the worker. Issues **ed25519-signed licence tokens** (`src/tokens.ts`)
that the Mac verifies offline. `POST /v1/license/activate` doubles as the daily refresh;
`GET /v1/license/:email` now requires auth. Admin endpoints behind `ADMIN_TOKEN`.
**Neither app reads it yet** — the wiring is tasks 9–11 of `docs/plans/2026-10-23-licensing.md`.

### `website/` — the site

Static HTML/CSS/JS, no build step. `assets/billing.js` talks to the billing worker;
`assets/buddy.js` redraws the Buddy characters in SVG; `assets/terminal.js` animates the hero.

## Data flow: a permission prompt answered from a locked phone

1. A headless reply runs with `--permission-prompt-tool` pointing at `claude-watch prompt-tool`.
2. The MCP server hands the prompt to `PromptBroker`.
3. `Pusher` sends an APNs notification with category `PROMPT_SHELL`, straight from the Mac to Apple.
4. The phone shows Allow / Always / Deny on the Lock Screen. Deny works locked; Allow needs Face ID.
5. The answer goes back over the relay (ciphertext) or Tailscale, in a 25 s background task.
6. `PromptBroker` resolves the MCP call; the run continues.
7. The action is written to `remote-log.jsonl`.

No step involves a server that can read anything.

## Where the money layer has to attach

Three insertion points, and no more:

1. **`WatchCore/Licence` (new).** Holds the current entitlement, the trial start, the offline
   grace clock. Everything else asks it a question like `licence.allows(.autoRetry)`.
2. **`WatchBridge`** rejects phone write commands with 402 when the licence does not allow them.
3. **The Mac app's Settings** has the licence screen: paste a key or sign in by email, see status,
   deactivate a machine.

The iPhone app never talks to the billing worker. It learns what it may do from the Mac's
`/v1/status`. See [W2](../workstreams/W2-licensing.md).

## Constraints that shape everything

- **Read-only toward Claude.** Session Watch never writes into Claude's own data except when moving
  a chat (backed up) and when typing into a window the user asked it to.
- **Claude windows read their chat list only at start-up.** This is why moving a chat needs both
  windows closed.
- **The desktop composer can be read but not written.** Writing means focus-stealing keystrokes or
  Accessibility value-setting whose state does not follow. Phone drafts therefore live in Session
  Watch, not in Claude's composer.
- **Usage is sampled every ~15 min by Claude itself.** Everything between samples is an estimate.
- **The relay adds 0.2–0.7 s per new stream.** Acceptable; Tailscale is the fast path when it works.
