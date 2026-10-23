# Product spec — what Session Watch does today

A complete inventory of shipped behaviour, written from the code. Use this to know what exists
before proposing anything new. Status: ✅ shipped · 🧪 on `next` · 📋 planned.

Last updated: 2026-10-23 (Mac 0.4.7, wire protocol 2).

---

## 1. Accounts and profiles

| | Behaviour |
|---|---|
| ✅ | **Profile discovery.** `~/Library/Application Support/Claude` plus every real folder in `~/Claude-Profiles/`. Display names come from the launcher applets in `~/Applications`. |
| ✅ | **Terminal profiles.** Every Claude Code config dir — `CLAUDE_CONFIG_DIR`, `~/.claude`, and each `~/.claude-*` that is signed in or has `projects/` — becomes its own terminal profile (`terminal`, `terminal:claude-1`, …), filed under the desktop account with the same account/org from its `.claude.json`. |
| ✅ | **Grouping by account + org.** Limits apply per account+org, so profiles signed into the same pair collapse into one row. Org names can be set with `orgNames` in `config.json`. |
| ✅ | **Chat ownership.** Chats are mirrored between profiles; each belongs to the profile whose window actually runs it, seen live from the desktop's CLI processes (only `CLAUDE_CODE_HOST_SESSION_ID`, `ACCOUNT_UUID`, `ORGANIZATION_UUID` are read) and remembered. |
| ✅ | **Per-account status**: free / working / limited, plus the running window and live chats with their task lists. |

## 2. Usage, forecasting and limits

| | Behaviour |
|---|---|
| ✅ | 5-hour and weekly usage percentages, token totals and current pace, per account. |
| ✅ | Usage % read from the desktop app's own samples (`plan-usage-history.json`, ~15 min). Between samples it is extrapolated from tokens using a tokens-per-% ratio learned per account. |
| ✅ | **Forecast**: time until each cap at the current pace, or "safe" when the window resets first. |
| ✅ | **Notifications**: account became free, a limit reset, a cap is ~30 min away (`warnBeforeCapMinutes`), a retry finished. |

## 3. Auto-retry (the core feature)

| | Behaviour |
|---|---|
| ✅ | When a limit resets, every chat that died on that limit is sent `continue` (configurable, `retryMessage`). |
| ✅ | Three modes, per account: **`ui`** (opens the chat in that profile's own Claude window via `claude://code/continue?session=…`, types, presses Return, restores focus; skips chats with an unsent draft), **`cli`** (`claude --resume <id> -p continue` in the chat's folder with that profile's bundled CLI, same permission mode, using a Keychain token), **`off`** (notification only). |
| ✅ | **Verification.** Every attempt is checked against the transcript. A new reply = done. Hitting the limit again = back to the queue. No reply within 4 min = a failed attempt (max 3, `maxAttempts`). Missing permissions pause the queue without consuming attempts. A chat you continue yourself drops out of the queue. |
| ✅ | `claude-watch queue --stats` compares UI vs CLI success rates. |
| ✅ | Manual retry of the whole queue or one item, including restarting one that gave up. |

## 4. Moving chats between accounts and orgs

| | Behaviour |
|---|---|
| ✅ | Move a chat to another window/org from the popover (⇄), from **All chats…**, or with `claude-watch move`. |
| ✅ | Claude windows read their chat list only at start-up, so the move runs while both windows are closed: **Restart now** (quit, move, reopen) or **Later** (next time both are closed). |
| ✅ | Every move is backed up in `~/Library/Application Support/claude-watch/moves/` and can be undone from **Recent moves** or `claude-watch moves --undo <id>`. |

## 5. System health and machine control

| | Behaviour |
|---|---|
| ✅ | Samples memory (with macOS memory pressure), swap, CPU load, thermal state and free disk every 5 s, with a 30-minute trend, plus the apps using the most memory or CPU. Helper processes count toward their app; each Claude profile is its own row. |
| ✅ | Rated **ok / under pressure / critical** from: swap > 75/90 %, free disk < 50/20 GB (configurable), 5-min load > 2×/4× cores, memory pressure warn/critical, thermal serious/critical. A level that has held for a minute notifies the Mac and pushes to the phone; it repeats only on a worsening, or after 30 minutes of being fine. |
| ✅ | **Actions from either device**: quit an app (⌘Q), kill a process (own processes only, never core macOS), close idle Claude windows, free disk (Trash, Xcode DerivedData, unavailable simulators, npm and Homebrew caches). |
| ✅ | **Auto-act** (off by default): after the Mac has stayed critical for a delay (2 min default), it closes idle Claude windows, quits the apps you listed, and cleans the chosen caches if disk is what is critical. Once per episode, and it reports what it did. |

## 6. The iPhone app

| | Behaviour |
|---|---|
| ✅ | Every account's status, usage, forecast and retry queue. |
| ✅ | Read chats live as they stream; reply; stop a working chat. |
| ✅ | **Queued replies**: replies sent while Claude works queue up and go out together as one message when the turn ends; ✕ removes one; **Send now** interrupts the turn and sends. |
| ✅ | Answer permission and question prompts. |
| ✅ | Start a new chat in any folder, in a chosen account, in the Claude desktop app **or** a terminal run (the choice is remembered). |
| ✅ | Retry now, cancel a retry, switch retry mode, move chats. |
| ✅ | Mac tab: system health section, with every machine action above. |
| ✅ | Face ID app lock. |
| ✅ | Message cache (300 messages × 40 chats) and preloading of the 6 most recent chats; folded tool calls. |
| ✅ | Demo mode (`try demo` on the first screen) with sample data, for App Review and screenshots. |
| 🧪 | Actionable notifications: Allow / Always / Deny straight from the notification. Allow/Always need Face ID; Deny works locked. |
| 🧪 | Drafts follow you between phone and Mac. |
| 🧪 | Live Activity and widgets show **Mac offline / asleep / app quit** properly. |
| 🧪 | Live work panel: running tool calls, subagents and background shells with timers. |
| 🧪 | Version and protocol mismatch banners, never blocking. |

## 7. Connectivity

| | Behaviour |
|---|---|
| ✅ | **Relay (default)**: `wss://relay.sessionwatch.lajward.co`, a Cloudflare Worker + Durable Object. Both sides dial out, so nothing is opened on either. End-to-end encrypted (X25519 + ChaCha20-Poly1305), key pinned in the pairing QR; the relay only ever sees ciphertext. |
| ✅ | **Direct over Tailscale**: the bridge listens on port 7433 (7434 for Next), but only on the Mac's Tailscale addresses and `127.0.0.1`. Other peers are dropped before any HTTP is read. Devices on a different Tailscale account are refused (`requireTailnetOwner`, via `tailscale whois`). |
| ✅ | Phone picks **auto** (Tailscale then relay), **direct** or **relay**. |
| ✅ | **Pairing**: a QR code plus a 6-digit code, good once, for 2 minutes, five wrong tries close it. The phone gets a random token; the Mac stores only its SHA-256 in `devices.json` (mode 600). Devices are revocable. Every remote action is logged to `remote-log.jsonl`. |
| ✅ | **Push** via APNs direct from the Mac (auth key in the Keychain, `claude-watch set-apns-key`). No other server. |
| ✅ | `keepAwakeWhenPaired` / `keepAwakeOnlyOnAC`. |

## 8. Buddy

| | Behaviour |
|---|---|
| ✅ | An animated character showing whether chats work or need you. Moods, most urgent first: needs you (waves, "!" bubble with the chat name), error (shakes, sweat drop), celebrating (confetti when a chat finishes), busy (walks along the bottom), sleeping. |
| ✅ | Three characters — Blobby, Pixel, Bolt — drawn in SwiftUI Canvas from one `BuddyPose`. |
| ✅ | Three places, each a setting: screen pet (floating panel above the Dock, draggable, walks while busy), Dock tile, menu bar item. |
| ✅ | Clicking opens the exact chat — desktop chats via `WatchModel.open`; terminal chats find the live `claude` pid and select its tab in iTerm2 / Terminal / tmux. |
| ✅ | Settings: size, walking, speech bubble, celebration, mood preview. |
| ✅ | On the iPhone: an animated mood banner on the chats tab. |

## 9. Terminal CLI

```
claude-watch                          # live dashboard: q quit · r refresh · R retry due chats now
claude-watch status [--json]
claude-watch queue [--stats]
claude-watch retry [profile] | retry --item <session-id>
claude-watch mode <profile> ui|cli|off
claude-watch probe [profile]          # dry run of the UI path
claude-watch set-token <profile>
claude-watch set-apns-key <p8> --key-id X --team-id Y
claude-watch profiles | terminal
claude-watch move "title words" --to 2 [--now]
claude-watch moves [--undo <id> [--now] | --cancel <id> | --now]
```

## 10. Non-functional

- Memory ~25–50 MB, idle CPU near zero.
- macOS 14+, iOS 18+.
- Permissions needed: Notifications, Accessibility (UI retries and prompt answering), Automation → Claude.
- Config at `~/Library/Application Support/claude-watch/config.json`; logs, queue state, retry log,
  moves backups, `devices.json` and `remote-log.jsonl` in the same folder.
- Everything is read from local files. Nothing is sent anywhere.

## What is conspicuously missing

- Any notion of a licence, a trial, a plan or a paying user.
- Any way to see, from outside the Mac, that the product is being used at all.
- Support for any agent other than Claude.
- Any platform other than macOS + iOS.
- Onboarding. First launch drops you into a window full of permission requests with no explanation.
- An uninstaller.
