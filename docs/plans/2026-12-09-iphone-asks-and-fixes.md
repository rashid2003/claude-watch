# iPhone asks and fixes (2026-12-08 / 09)

The user's asks from one long chat, and where each one stands. The work continued in the failover copy of that
chat (profile claude-3), which owns the branches below. Branch states are as of the hand-off on 2026-12-09.

## Rules the user set

- **Every important action needs a fallback the user can also choose on purpose**, and it must work with no
  physical access to the Mac or server. Users reach for the phone exactly when they can't reach the Mac.
- **Every failure says what happened, the specific cause, and what to do or how to avoid it.** "It didn't go
  through, the question is still open on the Mac", with no reason given, is the worst kind of bug.
- **Chat actions follow each agent's own way of doing it.** Offer only what that agent supports itself.

## Asks

| Ask | Status | Branch | Notes |
|---|---|---|---|
| Turn on terminal access from the iPhone on the user's Mac | ✅ done | — | `remoteRunCommand: true` in `config.json` (Settings › Run commands from iPhone) |
| Terminal session stays open between commands | ✅ committed | `feat/remote-shell` | See [terminal sessions](#terminal-sessions) |
| Rename / archive / delete chats from the iPhone, per agent | 🚧 | `feat/chat-manage` | Mac side committed as WIP; iPhone side still to do. See [chat actions](#chat-actions-per-agent) |
| Swipe a chat left / right to show its actions | 🚧 | `feat/chat-manage` | Chat list is a `ScrollView` + `LazyVStack`, so it needs a custom swipe row (`.swipeActions` only works in `List`) |
| Scroll-to-bottom button in a chat | 🚧 | `feat/chat-screen` | Main tracks `atBottom` but never draws a button. Earlier work-in-progress was in `claude-watch-ios-chat` (on an old branch, never committed) |
| Blank black page when a chat gets long | 🚧 | `feat/chat-screen` | Suspected: one huge `Text` per long reply with `.textSelection`; older pages inserted at index 0 under `.defaultScrollAnchor(.bottom)`; no cap on how many messages stay loaded |
| iPhone performance | 🚧 | `feat/chat-screen` | Grouping recomputed on every redraw; one `messages` array re-renders the whole list; the markdown cache is keyed by full text, so streamed text is parsed again on every change |
| Attachments in existing chats (replies) | ✅ merged | PR #19 | New chats already had them (PR #17) |
| Mac keeps asking for the password (Keychain) | ✅ committed | `fix/keychain-prompts` | See [Keychain prompts](#keychain-prompts) |
| "Did not go through, the question is still open on the Mac" | 🚧 | `fix/answer-reliability` | Find every way an answer is delivered and every way it fails. Give a clear cause on every failure, add fallbacks, and document them in `docs/ANSWER-DELIVERY.md` |

## Terminal sessions

`main` at PR #18 ran `$SHELL -c '<cmd>'` under `script`. The chat ended as soon as the command finished.

Now the run is an interactive login shell under `script`:

- The first command is optional. Without one, the chat is just a shell, titled `shell · <folder>`.
- After that command, the shell stays open. Each reply is typed in as the next command, until `exit`, Ctrl-D, or
  the window closing.
- `<id>.shell` records the session's own tty and pid. ^C sends SIGINT to the foreground job only (`ps -o tpgid=`,
  then `killpg`), so the shell survives. This was checked live: `sleep 30` was interrupted, and the next command
  ran.
- A session shows as working only while it prints (`CommandRuns.quietAfter`, 4 s). Otherwise it's idle, and no
  "finished" push fires after every command.
- Output cleaning drops zsh's PROMPT_SP mark (`%` padded to the full width) and collapses repeated blank lines.
- Lines typed into a session go to the remote log, the same as `run-command`.
- Protocol: `SessionInfo.isShell` and `NewChatSupport.shellSessions`. Phones send an empty command only to Macs
  that have the flag.
- Limits: the output is cleaned text, not a terminal emulator, so full-screen programs (vim, top, the claude TUI)
  don't render. There are no Tab or arrow keys yet. The chat shows the last 400 lines.

## Chat actions per agent

| Agent | Rename | Archive | Delete | Agent's own mechanism |
|---|---|---|---|---|
| Claude desktop app | ✅ | ✅ | ✅ | The record's `title` + `titleSource: "user"`; `isArchived` + `archived-sessions.idx`; delete leaves a `deleted_<id without local_>` file holding the time in ms |
| Terminal `claude` CLI | ✅ | — | — | `/rename` appends `custom-title` and `agent-name` lines to the transcript. The CLI has no local archive or delete |
| Terminal sessions from the phone | — | — | end / remove | Session Watch's own: SIGHUP the shell; delete the files of an ended run |

- **Desktop window closed:** the change is written straight into the app's files. The app reads its chat list at
  start-up. A delete moves the record and transcripts to `deleted-chats/`, from where they can be restored.
- **Desktop window running:** the change is made through the window's own UI.
  - If the UI can't be used (screen locked, Accessibility denied, window busy), the change is queued for when
    the window closes. The phone is told why and can restart the window now or cancel, the same model as moves.
  - Not yet checked against the real app: both Claude windows on the Mac (Claude 2, Claude 3) were signed out and
    "out of date" when this was mapped.

## Keychain prompts

- **Cause:** since PR #15, `LiveUsage` read Claude Code's own `Claude Code-credentials[-hash]` items whenever the
  cached token expired, and retried 6 h after a Deny. Claude Code rewrites those items when it renews its login,
  which drops "Always Allow", so the user got one prompt per account, coming back every few hours.
- **Fix:** live usage per CLI config dir is now **off** by default.
  - Numbers come from the status line's `.usage-cache.json`, the desktop app and transcripts, and the app says so.
  - "On request" reads the Keychain once per click. A Deny is never retried on its own.
  - Session Watch's own items are checked by their attributes (which never prompts), read once per process, and
    trusted by both the app and its CLI.
- **Once only:** items written by the old CLI (CLI token, APNs key) may prompt one last time.
- **Not an option:** a token from `claude setup-token` reportedly can't read usage (it lacks the `user:profile`
  scope).
