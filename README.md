# claude-watch

A small Mac app (main window plus a menu bar item) and terminal dashboard that watches several
Claude desktop profiles on this Mac, and resumes chats that died on a usage limit once it resets.

- **Status per account**: free / working / limited, running window, live chats and their task lists
- **Usage**: 5-hour and weekly %, token totals, current pace
- **Forecast**: time until each cap at the current pace, or "safe", meaning the window resets first
- **Notifications**: an account becomes free, a limit resets, a cap is ~30 min away, a retry finishes
- **Auto-retry**: after a limit resets, sends `continue` to every chat that failed on it,
  using UI automation, the CLI (`--resume`), or notify-only, chosen per account

Everything is read from local files. Nothing is sent anywhere.
Memory is about 25–50 MB, with idle CPU near 0.

## Install

```bash
./install.sh
```

This builds `~/Applications/ClaudeWatch.app` and `~/.local/bin/claude-watch`, then launches the app.
The main window has Overview (accounts, retry queue, moves), Chats, iPhone (pairing) and Settings
(also ⌘,). Settings › Appearance turns the menu bar item and the Dock icon on or off (one stays on)
and sets Launch at login; opening the app again shows the window. On first launch, allow:

- **Notifications**
- **Accessibility**, needed for UI-mode retries (System Settings › Privacy & Security › Accessibility)
- **Automation → Claude**, used to open a chat in the right window

## Terminal

```bash
claude-watch                  # live dashboard: q quit · r refresh · R retry due chats now
claude-watch status [--json]  # one-shot
claude-watch queue [--stats]  # retry queue / UI-vs-CLI success comparison
claude-watch retry [profile]  # retry waiting chats now, even while the account is still limited
claude-watch retry --item <session-id>  # retry one queued chat now (also restarts one that gave up)
claude-watch mode <profile> ui|cli|off
claude-watch probe [profile]  # dry-run of the UI path: opens a chat, types nothing
claude-watch set-token <profile>
claude-watch profiles
claude-watch move "title words" --to 2 [--now]   # move a chat to window claude-2-… (see below)
claude-watch moves [--undo <id> [--now] | --cancel <id> | --now]
```

## Moving chats

Hover a chat in the popover and click ⇄, or open **All chats…** on an account, to move a chat to
another window / org. Claude windows only read their chat list at start-up, so the move runs while
both windows are closed: choose **Restart now** (Session Watch quits them, moves the chat, reopens them)
or **Later** (it runs the next time both are closed). Every move is backed up in
`~/Library/Application Support/claude-watch/moves/` and can be undone from **Recent moves** or with
`claude-watch moves --undo <id>`. Name orgs in the menus with `orgNames` in `config.json`.

```bash
claude-watch move "chat title words" --to 2          # window claude-2-…
claude-watch move local_… --to 1:eb9c --now          # window 1, org eb9c…, restart now
claude-watch moves                                   # pending + history
```

## System health

The **system** section of the main window, and the Mac tab on the iPhone, show memory (with macOS
memory pressure), swap, CPU load and free disk with a 30-minute trend, plus the apps using the most
memory or CPU. Helper processes count toward their app, and each Claude profile is its own row.

The Mac is rated **under pressure** or **critical** from: swap over 75 / 90 %, free disk under 50 / 20 GB
(set in Settings), 5-minute load over 2× / 4× the core count, memory pressure warn / critical, and thermal
serious / critical. Once a level has held for a minute you get a notification on the Mac and a push
on the iPhone (switch it off under **notify › mac under pressure**). It repeats only when things get
worse, or after the Mac has been fine for 30 minutes.

From either device you can **Quit** an app (like ⌘Q), **Kill** a process (your own processes only,
never core macOS ones), **close idle Claude windows** (profiles with no chat working or waiting on you),
and **free disk** (Trash, Xcode DerivedData, unavailable simulators, npm and Homebrew caches).

**Auto-act** (Settings › system health, off by default): once the Mac has stayed critical for a
delay (2 minutes by default), Session Watch closes idle Claude windows and quits the apps you listed,
and cleans the chosen caches if disk is what's critical. It does this once per episode and tells you what it did.

## Retry modes

| Mode | How | Needs |
|---|---|---|
| `ui` (default) | Opens the chat in that profile's own Claude window (`claude://code/continue?session=…` sent to that process), types the message, presses Return, then gives focus back to the previous app. Skips chats with an unsent draft. | Accessibility + Automation |
| `cli` | `claude --resume <id> -p continue` in the chat's folder, using that profile's bundled CLI and the same permission mode as the chat | a token per profile: run `claude setup-token` while signed in as that account, then `claude-watch set-token <profile>` (stored in Keychain) |
| `off` | Notification only ("X is free: 3 chats to resume") | — |

Every attempt is checked against the transcript. A new reply means done. Hitting
the limit again sends the chat back to the queue. No reply within 4 min counts as
a failed attempt (max 3). Missing permissions pause the queue without using up
attempts. Chats you continue yourself drop out of the queue. `claude-watch queue --stats`
compares the two modes.

## How accounts are identified

- Profiles are `~/Library/Application Support/Claude` plus each real folder in
  `~/Claude-Profiles/`. Names come from the launcher applets in `~/Applications`.
- Limits apply per **account + org**. Profiles signed into the same account and org
  are shown as one row (e.g. the default Claude.app window).
- Chats are mirrored between profiles, so each one belongs to the profile whose
  window actually runs it. This is seen live from the desktop's CLI processes
  (only `CLAUDE_CODE_HOST_SESSION_ID` / `ACCOUNT_UUID` / `ORGANIZATION_UUID` are read) and remembered.
- Usage % comes from the desktop app's own samples (`plan-usage-history.json`, ~15 min).
  Between samples it's extrapolated from tokens, using a tokens-per-% ratio
  learned for each account.
- Terminal accounts: **Settings › live usage**, per CLI config dir. **Off** (the default) never reads
  Claude Code's Keychain login, so macOS never asks for a password because of it. Usage then comes from the status
  line cache, the desktop app and transcripts. **On request** reads the login once per click on
  **Read Claude Code login**, then uses the usage API until that token expires. Nothing is read on a timer.
  Session Watch's own Keychain items (CLI tokens, APNs key) are read at most once per run, and a Deny is
  remembered, not asked again.

## Config

`~/Library/Application Support/claude-watch/config.json`:

```json
{
  "defaultRetryMode": "ui",
  "retryMessage": "continue",
  "retryDelaySeconds": 60,
  "maxAttempts": 3,
  "maxFailureAgeHours": 12,
  "warnBeforeCapMinutes": 30,
  "pollSeconds": 15,
  "profiles": { "work": { "retryMode": "cli", "name": "Work", "hidden": false } },
  "cliExtraArgs": []
}
```

Logs, queue state and the retry log are in the same folder.

## iPhone remote (ClaudeRemote)

`iOS/ClaudeRemote.xcodeproj` is an iPhone app that talks to a bridge inside
ClaudeWatch.app. From the phone you can:

- see every account's status, usage, forecast and retry queue;
- read chats live and reply to them;
- stop a working chat;
- answer permission and question prompts;
- start new chats, or open a terminal session on the Mac;
- rename, archive and delete chats;
- follow sub-agents and answer the prompts inside them;
- retry now, cancel a retry, switch retry mode;
- move chats.

**Terminal sessions.** Off until you turn on Settings › **Run commands from iPhone** on the Mac
(`"remoteRunCommand"`). Then Mac tab › run command: **open shell** (empty) or **open & run**. The session is an
interactive login shell that stays open: each reply is typed in as the next command, until `exit` or the
window closes. ^C stops only the foreground job, never the shell. A session counts as working only while it prints, so
there is no "finished" push after every command. End it from its menu, then remove it from the list.

**Managing chats.** Swipe a chat right for open on Mac / stop, left for what its agent supports. The same items
are in the row's context menu and the chat's own menu.

| Chat | Can do | How |
|---|---|---|
| Claude desktop | rename, archive / unarchive, delete | In the running window's UI. With the window closed, in the app's own storage |
| Terminal `claude` | rename | What `/rename` writes. The CLI has no archive or delete |
| Terminal session from the phone | end, then remove | Ends its shell; remove drops it and its output |

When the window's UI can't be used (screen locked, no Accessibility, the window busy), the change is
**queued** until that window closes. The phone shows it with **restart the window now** or cancel. A delete never erases:
the record and its transcripts move to `deleted-chats/` in the support folder, and a tombstone takes their place,
as the app's own delete does. There is no restore button yet.

**Answering from the phone.** Every answer has a usual path, a check that it worked, and fallbacks. Full matrix:
[docs/ANSWER-DELIVERY.md](docs/ANSWER-DELIVERY.md).
- An answer is matched to the open copy of the prompt (same tool call), so a prompt seen twice (hook and
  transcript) is answered once. "Gone" with nothing pending counts as already answered.
- After a key press the Mac waits up to 15 s, then reads the terminal's screen before it reports a failure.
- Terminal.app keys need the chat's tab in front and the Mac unlocked. When it's locked, nothing is typed and the
  phone offers the other ways. The prompt hook holds terminal prompts for up to 4 h while a phone is paired.
- A failure says **what** happened, **why**, and **what to do**, with buttons for the other ways:
  **continue in background** (take-over: ends `claude` in the terminal and continues the chat as a background run
  with your answer, so later prompts come to the phone), **start in background** (a new chat with no window),
  **open on Mac**, **try again**. The Mac logs the same text in `remote-log.jsonl` (`issue`, `advice`).

**Sub-agents.** A chat stays working while its sub-agents run. Each Agent / Task call shows as its own block
in the chat, with type, task, timer and current step. Tap it to read that sub-agent's transcript. Prompts fired inside
a sub-agent reach the phone, and its notification, with the sub-agent's name, and can be answered like any other prompt.

**Long chats.** Replies render as markdown (code boxes with copy). The list shows the last 200 messages and
**load earlier** pages back. A ↓ button jumps to the end. **select text…** in a reply's menu opens it for selecting any part.

**Reaching the Mac.** The bridge listens on port 7433, but only on the Mac's
[Tailscale](https://tailscale.com) addresses and `127.0.0.1`. Other peers are
dropped before any HTTP is read. Devices signed into a different Tailscale account
than the Mac are refused too (`"requireTailnetOwner": true`, using `tailscale whois`). Install Tailscale on the Mac and on the iPhone,
signed into the same tailnet, and the phone reaches the Mac from anywhere.

**Or through the relay.** Without Tailscale, the phone can go through the Session Watch relay
(`wss://relay.sessionwatch.lajward.co`, a Cloudflare Worker in [`relay/`](relay/)).
- Both the Mac and the phone dial out to the relay, so nothing has to be opened on either side.
- Each connection is end-to-end encrypted with a key pinned in the pairing QR. The relay only ever passes ciphertext.
- On the Mac, the relay is on by default: Settings → **Connect through relay**, or `"relayEnabled"` / `"relayURL"` in the config.
- On the phone, the Mac tab chooses **auto** (Tailscale first, then the relay), **direct** or **relay**.
- Phones paired before the relay existed need to pair again.

**Pairing.**
1. In the menu, click **iPhone…**. This shows a QR code and a 6-digit code.
2. In Session Watch on the iPhone, tap **Pair** and scan the QR code, or enter the host, port
   and code by hand.

The code works once, for 2 minutes, and five wrong tries close it. The phone
gets a random token. The Mac stores only its SHA-256, in `devices.json`
(mode 600). You can revoke devices in the same window. Every remote action is
logged to `remote-log.jsonl`.

**How commands run.**

| Action | How |
|---|---|
| Reply | Headless `claude --resume <id> -p <text>` with that profile's CLI token (`claude-watch set-token <profile>`). Without a token, it's typed into the desktop window instead. Refused while the chat is working. |
| Prompts in headless replies | They go to the phone through `--permission-prompt-tool` (the `claude-watch prompt-tool` MCP server). |
| Prompts in the desktop window | Found from the transcript: an unanswered tool call with no new output. Answered by pressing the window's button through Accessibility. |
| Prompts in terminal chats | The prompt hook holds the request and gets the answer. Without the hook, the key is written to the session (tmux / iTerm2) or pressed in Terminal.app. Fallbacks: see Answering from the phone. |
| Stop | SIGINT to the headless run, or the window's Stop button, or Esc |
| New chat | `claude://code/new?folder=…&q=…` sent to that profile's window |

**Push notifications** (optional). Needed for prompts, finished or failed
chats, and account events. In the Apple Developer portal, create the App ID
`dev.lajward.SessionWatch` with Push Notifications and an APNs auth key (`.p8`),
then run:

```bash
claude-watch set-apns-key AuthKey_XXXX.p8 --key-id XXXX --team-id YYYY
```

The key is kept in the Keychain. The Mac sends straight to Apple's push
service; there is no other server.

**Building the app.** Open `iOS/ClaudeRemote.xcodeproj`, then set your team
under Signing & Capabilities and run it. In the Simulator, pair with
`127.0.0.1` and port `7433`.

Set `"bridgeEnabled": false` in the config to turn the bridge off. Two related
settings are `"keepAwakeWhenPaired"` (keeps the Mac awake while a phone is
paired) and `"keepAwakeOnlyOnAC"`.

## Development

```bash
swift build && swift test
swift run claude-watch status
```

`Sources/WatchCore` holds the readers, forecaster and retry engine.
`Sources/claude-watch` is the terminal UI and `Sources/ClaudeWatch` is the Mac app.
`Sources/WatchProtocol` holds the wire types shared with the iPhone app, and
`Sources/WatchBridge` is the HTTP/WebSocket bridge, pairing, prompt broker and push sender.
