# Session Watch roadmap

The aim is for the phone to feel like the Claude app itself. You see what every chat is doing, answer it from anywhere, and never lose what you typed.

Status: ✅ shipped · 🧪 on `next`, being tested in Session Watch Next · 🚧 in progress · 📋 planned.
Last updated: 2026-12-09.

## How work lands

1. Each feature is built on its own `feat/*` branch, then merged into **`next`** (worktree `~/Development/claude-watch-next`).
2. **Session Watch Next** (`VARIANT=next scripts/release-mac.sh`) runs next to the installed app: bundle `dev.lajward.SessionWatch.next`, data in `claude-watch-next`, port 7434, its own relay room. It's tested with the iPhone Simulator, so the installed Mac app and the TestFlight build on the phone stay untouched.
3. When a task is done, it's merged to `main`, then Session Watch (Mac) and the TestFlight iPhone app are released from it. Session Watch Next is Mac-only: there is no iPhone Next app.

## Shipped

| | Item | Notes |
|---|---|---|
| ✅ | Relay at `relay.swatch.lajward.dev` (`relay.sessionwatch.lajward.co` retired 2026-12-05) | Cloudflare Worker + Durable Object, end-to-end encrypted, key pinned in the pairing QR |
| ✅ | Relay by default, Tailscale opt-in | PR rashid2003/claude-watch#1. Connect via: relay (default) · auto · direct |
| ✅ | Phones paired before the relay pick up its details | `/v1/status` carries `relay` |
| ✅ | Queue replies while Claude works | Mac `ReplyQueue`. A chat's queued replies are sent together when the turn ends. ✕ removes one. Installed Mac 0.4.0 |
| ✅ | Faster chat loading | Mac `TranscriptCache`; phone `MessageCache` (300 messages × 40 chats) and preloads the 6 most recent chats |
| ✅ | Fold tool calls | Two or more in a row fold into one row. Menu: hide tool calls / collapse all |
| ✅ | Recover from a dead relay listener; no reconnect storms | Phone build 202610080636. Pull to refresh only skips the backoff wait |

## ✅ Released: Mac 0.11.0 · iPhone build 202612090521 (2026-12-09)

PR #21 (`release/0.11.0`) + PR #22 (version). Mac 0.11.0 (build 202612090518) is notarized, stapled and installed. iPhone
build 202612090521 was uploaded to TestFlight; Apple's processing wasn't checked. Tests were skipped for the release build at
the user's request; the merge into `main` had 659 passing. Every release is listed in [CHANGELOG.md](CHANGELOG.md), and the
asks behind this one are in [plans/2026-12-09-iphone-asks-and-fixes.md](plans/2026-12-09-iphone-asks-and-fixes.md).

| | Item | Branch | Notes |
|---|---|---|---|
| ✅ | **Terminal sessions stay open** | `feat/remote-shell` | Interactive login shell under `script`. Each reply is the next command. ^C goes to the foreground job only. Working only while it prints. Behind `remoteRunCommand` |
| ✅ | **No recurring Keychain prompts** | `fix/keychain-prompts` | Live usage per CLI dir: off (default) / on request (`UsageLoginPolicy`). Own items read once per run, Deny remembered. `set-token terminal:<dir>` |
| ✅ | **Rename / archive / delete chats** | `feat/chat-manage` | Per agent kind (`ChatActions`). iPhone swipe + menus. Queued while the window's UI can't be used, with restart now / cancel (`chat-edits.json`). Deletes go to `deleted-chats/` |
| ✅ | **Answers that arrive, failures that explain** | `fix/answer-reliability` | Matched to the open prompt copy. Terminal screen checked before failing. `DeliveryIssue`: what / why / what to do. Take-over, start in background, open on Mac. [ANSWER-DELIVERY.md](ANSWER-DELIVERY.md) |
| ✅ | **Chat screen for long chats** | `feat/chat-screen` | One lazy row per markdown block (no blank page). Last 200 messages windowed, load earlier, ↓ jump to end, select-text sheet |
| ✅ | **Sub-agents** | `feat/subagents` | Keep a chat working. Prompts inside them detected, named and answerable. Blocks in the chat. `GET /v1/chats/<chat>/agents/<agent>/messages` transcript sheet |

**Still open from this batch**
- Desktop windows: the Accessibility path for rename / archive / delete in an open window is not checked against the real Claude app
- No restore button for deleted chats (the backup in `deleted-chats/` is there, `ChatEditor.restore` exists)
- Mac menu bar shows no queued chat edits and no sub-agent list
- iPhone ChatView stays open after archiving or deleting that chat
- Take-over and the 4 h hook hold are not tested live
- Notification answers that take over 25 s (background task limit) are not reported back
- "Always" from a notification action is ignored
- The attach button with an older Mac (one that takes no attachments) is not checked
- Terminal sessions: output is cleaned text, so vim, top and the claude TUI don't render; no Tab / arrow / Esc keys yet; last 400 lines only
- After installing 0.11.0, the CLI token and APNs key stored by the old build may prompt once more ("Always Allow" ends it)
- Run `swift test` on the 0.11.0 code (skipped for the release build)
- Check that TestFlight build 202612090521 finished processing and installs on the phone
- The iPhone marketing version is still 1.0; give releases real versions (match the Mac's)
- The notarytool keychain profile `session-watch-notary` that `release-mac.sh` expects is missing; 0.11.0 was notarized with the App Store Connect key instead

## 🚧 Mac 0.5.0 + iPhone — answer everywhere (`feat/answer-everywhere`, in TestFlight testing)

| | Item | Notes |
|---|---|---|
| 🚧 | Terminal prompts answerable from the phone | Prompt hook on by default in every `~/.claude*`; chats started before it get the key pressed in Terminal / iTerm2 / tmux (`1`, option digit, Esc). Verified live on Claude Code 2.1.337 |
| 🚧 | Questions and plans from the phone | `AskUserQuestion` options / multi / typed answer, `ExitPlanMode` approve / keep planning; "always" uses Claude Code's own suggestions |
| 🚧 | Buddy: everything that needs action | Right-click + menu bar list with Open / Ignore / Ignore all; × on the bubble; ignored chats return when they change |
| 🚧 | Where a click opens | Terminal chats → terminal tab or Session Watch; Claude app chats → window or Session Watch. Mac notifications follow it |

## 📋 Next, in order (detail: [plans/2026-12-05-asks-backlog.md](plans/2026-12-05-asks-backlog.md))

| # | Phase | Contents |
|---|---|---|
| 1 | Daily-use fixes | Usage "no data" bug · accounts sorted by activity (idle/not running last) · remove / re-add accounts · limit-hit actions + hide composer when typing can't work · Mac app lightweight budget |
| 2 | Updates + announcements | Remote manifest: forced update (min version), soft update banner, in-app announcement pages · Mac self-updater (appcast) · anonymous usage counts |
| 3 | New chat | Account picker, terminal/desktop accounts per mode · pre-flight check · open a terminal and type commands |
| 4 | Lock screen | Live Activity with the needs-action list and Approve / Deny / answer buttons · push for every needs-action chat (APNs key on the Mac) |
| 5 | Many Macs, many devices | Phone, Watch and every Mac manage every paired Mac and account; local tunnel or our relay |
| 6 | Apple Watch app | Needs-you list, answer, limits, complication |
| 7 | SaaS dashboard | Downloads, actives, versions, relay vs local traffic, licences, revenue |
| 8 | Launch | Landing, onboarding, subscription, policies (with a lawyer), App Store, Product Hunt; Google Play only if an Android app is built |
| 9 | All agents | Codex, Gemini CLI, Cursor, Aider… |

## On `next` (testing in Session Watch Next)

| | Item | Branch | Notes |
|---|---|---|---|
| 🧪 | **Allow / Deny in the notification** | `feat/actionable-prompts` | Categories `PROMPT`, `PROMPT_ALWAYS`, `PROMPT_SHELL(_ALWAYS)`. Allow/Always need Face ID; Deny works locked. With the app lock on, Bash prompts offer only Deny/Open. Answered in a 25 s background task; if it fails, a local notification says so |
| 🧪 | **Open at login** | `feat/launch-at-login` | `SMAppService.mainApp`, registered once on first launch, Settings toggle shows the real status and handles "requires approval" |
| 🧪 | **Drafts follow you** | `feat/draft-sync` | Phone ↔ Mac via `POST /v1/chats/{id}/draft` and `Snapshot.drafts`. The desktop composer is read (2 s, only for chats a phone has open), never written |
| 🧪 | **Live Activity shows "Mac offline"** | `feat/live-activity-offline` | 12-min `stale-date` and 5-min heartbeats (priority 5). The phone marks it offline after 30 s without the Mac in the foreground |
| 🧪 | Session Watch Next | `next` | Side-by-side build: shares the engine lock, skips keychain reads and the login item |
| 🧪 | Chats list rows follow their section | `next` | A chat moving from working to recent could keep its old row (lazy stack keyed rows by id across sections) |
| 🧪 | Scan cache v3 | `next` | Old caches rescan once so live work is right from the start (~1–2 min on first launch) |
| 🧪 | Revokes are logged | `next` | `remote-log.jsonl` gets `revoke … by mac/phone`. A device list emptied at 06:37 today had no trace |
| 🧪 | **See what a chat is doing, like the Claude app** | `feat/live-work` | `WorkTracker` follows running tool calls, subagents (their own `subagents/agent-*.jsonl` files) and background shells/monitors; ends them on results, task notifications (user entries, mid-turn `queued_command` and `task_status` attachments), TaskStop or interrupts. Phone: "live" panel under the tasks with timers and each subagent's current step; chats list shows `↳ 2 agents · Bash: swift test`. Checked in the Simulator against Session Watch Next |
| 🧪 | **iPhone app version on the Mac; update hints** | `feat/devices-offline` | `WireProtocol.current = 2` (no number = 1; bump rules in `Versions.swift`). The phone sends `X-Session-Watch-Version/-Build/-Protocol` on every request; the Mac keeps `Device.client` and shows "App 1.3 (build) · protocol 2" under each paired device, with "Update Session Watch on this iPhone" when it's older. `/v1/status` carries `protocolVersion`; on a mismatch the phone shows a dismissible banner: "Update Session Watch from TestFlight" or "… on the Mac". Never blocks |
| 🧪 | **Live Activity goes offline when the Mac sleeps or quits** | `feat/devices-offline` | On `willSleep` and on quit the Mac sends one priority-10 update with `offline: "sleep"/"quit"`, `connected: false` and a stale date of now (so older widget builds show offline too), waiting up to 2 s. Nothing more until `didWake`, when the next snapshot goes out at once. Says "Mac asleep" / "Mac app quit". A push that never left the Mac is retried on the next snapshot |
| 🧪 | **Mac release script bumps the version** | `feat/release-tooling` | `scripts/MAC_VERSION` holds the last release. Default bumps the patch; `BUMP=minor\|major\|none` or `VERSION=x.y.z`. Written only after notarization succeeds, never for `VARIANT=next`. `DRY_RUN=1` prints the version and stops. No commits or tags |
| 🧪 | **Relay metrics without content** | `feat/release-tooling` | Streams, bytes each way, errors by kind, auth failures, active Mac rooms; per deployment and in total. Rooms batch counters for 5 s into a `RelayMetrics` Durable Object. `GET /v1/metrics` with the `METRICS_TOKEN` secret. No payloads, ids, keys or IPs. Not deployed yet |
| 🧪 | **Terminal chats from every CLI account** | `feat/multi-cli-accounts` | Each `claude` config dir (`CLAUDE_CONFIG_DIR` or `~/.claude`, plus `~/.claude-*` that is signed in or has `projects/`) gets its own terminal profile (`terminal`, `terminal:claude-1`, …) filed under the desktop account with the same account/org from its `.claude.json`. Replies run with that dir's `CLAUDE_CONFIG_DIR`; a chat in two dirs shows once (newest transcript). The prompt hook edits the real file behind a symlinked `settings.json`. `claude-watch terminal` lists each dir |

## Needs a real device

- Notification actions from the Lock Screen, with the app killed, over the relay
- Live Activity offline look in every Dynamic Island size; no false "offline" from late low-priority pushes
- Desktop → phone drafts: whether the Mac can tell which chat a Claude window shows (URL id or title). If it can't, desktop drafts never appear
- Accessibility for Session Watch Next is a separate permission (its own bundle id)
- Lid closed / Apple menu › Sleep: the Live Activity says "Mac asleep" within seconds; on wake it's current again without opening the app. Also quitting Session Watch ("Mac app quit"), and a dark wake (Power Nap) not flipping it back
- The goodbye push leaves before Wi-Fi drops on sleep (the Mac waits at most 2 s); if not, it still goes stale after 12 min as before
- Paired devices show the TestFlight build's version once it has connected; an old TestFlight build shows "version unknown" plus the update warning
- Relay mode in the iPhone **Simulator**: the in-app `NWListener` never accepts (`SO_NECP_LISTENUUID failed`), so the Simulator shows "mac unreachable" over the relay. Use direct mode there (debug builds pair with `SIMCTL_CHILD_SW_PAIR='<QR JSON>'`). Real phones are unaffected

## Needs you

- **Relay metrics**: after `feat/release-tooling` is merged and the relay deployed, set the token once: `cd relay && npx wrangler secret put METRICS_TOKEN` (a long random value, e.g. `openssl rand -hex 24`). Until then `/v1/metrics` answers 404. Read: `curl -H "Authorization: Bearer <token>" https://relay.swatch.lajward.dev/v1/metrics`
- **Mac release**: commit `scripts/MAC_VERSION` after a release ("Release the Mac app as x.y.z"); the script doesn't. For 0.11.0 it was done in PR #22
- **Notarization profile**: create it once so `release-mac.sh` stops falling back: `xcrun notarytool store-credentials session-watch-notary --key <AuthKey .p8> --key-id <id> --issuer <issuer>`
- **Desktop rename / archive / delete in an open window**: sign in to one Claude desktop window (Claude 2 and Claude 3 were signed out and "out of date"), so the Accessibility path can be mapped and checked against the real app

## Later

| | Item | Notes |
|---|---|---|
| 📋 | **Version history page** | The user asked for a page that shows how far the apps have come. It goes in the Mac app (Settings › About › Versions), the iPhone app (Mac tab › versions, and "what's new" after an update) and the website (`/changelog`). Each release shows its date, its Mac version and iPhone build, and what came in. Source: [CHANGELOG.md](CHANGELOG.md), served with the OTA manifest (`/app/v1/manifest.json` or a sibling `changelog.json`), so the apps show new entries without an app update. The release scripts add the entry |
| 📋 | **Best account by usage AND reset time** | Same rule as the CLI picker (`~/.claude/scripts/claude-pick-profile.py`, used by `claude`, `/archive` → fresh chat and failover moves): **roomy** (weekly ≤ 90%, 5h ≤ 70%; a 5h window resetting within 30 min counts as fresh) before **tight** before **spent** (5h or weekly ≥ 99%). Roomy/tight: the account whose **weekly resets soonest** first, in 12 h buckets (use it or lose it: weekly left-over is gone at the reset), then max(5h, weekly). Spent: whichever frees up first. Where it shows: (1) a new chat from the phone or Mac defaults to that account, with the reason ("weekly resets Thu 18:30, 40% left"); (2) the accounts list is sorted by it and marks "use next"; (3) when a chat's account passes 95%, suggest moving it to the best one (one tap, via the chat-mover/failover copy); (4) every account spent → "claude-2 frees up Thu 18:30" on the Lock Screen and in the Live Activity instead of only the busiest. Port the rule into `WatchCore` (unit tests from the picker's cases) so phone and CLI never disagree; `LiveLimits.headline` keeps "limited first, soonest back" |


## Decisions

- **Relay first.** On rashid's network Tailscale can't reach its control plane. The relay works anywhere, adding about 0.2–0.7 s per new stream.
- **Queued replies go out together as one message**, like the desktop app's queue, rather than one turn each.
- **Phone drafts stay in Session Watch on the Mac, not in the Claude composer.** Writing there means posting keystrokes to a background Electron window (it needs focus, so it would steal it) or setting the editor's value through Accessibility (its own state doesn't follow, so the text can vanish or be sent wrong). Reading the desktop composer is safe and is done.
- **The cache is only for speed.** The Mac's copy always replaces what the phone cached once it arrives.
- **New work runs in Session Watch Next first**, so the installed app and the phone keep working while features are tried.
