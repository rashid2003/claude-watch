# Session Watch changelog

Every release of the Mac app and the iPhone app (TestFlight), newest first. This file is the source for the
planned version history page (see [ROADMAP.md](ROADMAP.md), "Version history page").

The iPhone app's marketing version is still 1.0, so its builds are listed by build number (`yyyyMMddHHmm`).

## Mac 0.14.0 and iPhone 202612291831 — 2026-12-29

PRs #41, #42, #43. Mac app signed, not notarized; iPhone build uploaded to TestFlight. No relay change.

- **Pick the model and effort of a new chat** (terminal chats, in the background or in a window).
- **See and change them in a chat**: a line under the title, such as "opus 5.6 · high effort". Tap it to change them for
  that chat only. While Claude is working, the change waits for the turn to end. Needs the Mac app of the same release.
  In an open terminal the Mac types `/model` and `/effort`, then puts back the default Claude Code saves with them.
- **One confirmation at a time**: several prompts in a chat show one after the other, oldest first, and several questions in
  one prompt go step by step with a check before sending.
- **The phone's chat list matches the Mac**: sessions holding only commands such as `/clear` are gone, a chat left with
  `/clear` leaves the list, a chat that hit its limit and went on as a copy shows once, and chats with no open window are
  listed apart as "closed".
- **Recaps**: Claude Code's "while you were away" recap shows on the chat's row and above the reply box.
- **Same buddy on both**: the character picked on the Mac or the iPhone shows on both, and chats ignored on the Mac don't
  worry the phone's.
- **Faster after sleep**: the Mac dials the relay at once when its network returns, waits at most 15 s between tries (was
  60) and notices a wake macOS didn't announce; the open iPhone app retries every 5 s at most (was 30).
- **A notification when any chat finishes or fails**, with the start of Claude's answer. Before, only chats used from the
  iPhone in the last day sent one.
- **Notification settings page** (Mac tab → notifications): what to hear about, only chats used from the iPhone, not while
  you're at the Mac, and sound.

## iPhone 202612280456 — 2026-12-28

PR #38. Uploaded to TestFlight. No new Mac app or relay.

- **Opening a chat on the iPhone clears its notifications**, as does coming back to one left open or answering its
  prompt in the app. Notes that only say "A chat needs you" clear when the app opens. A chat already on screen no longer
  shows a banner about itself.

## Mac 0.13.0 · iPhone 202612280432 — 2026-12-28

PR #36. The Mac app is signed and installed, not notarized. The iPhone build was uploaded to TestFlight. The relay is
deployed with the push key and Apple accepts it (production only: Xcode debug builds get no pushes). 691 tests passed
before the merge.

- **Notifications need no setup and no Apple developer account.** The Mac sends them through our relay, which holds
  Apple's push key. What they say is sealed for the iPhone, so neither the relay nor Apple can read it. "Set up push…"
  and `claude-watch set-apns-key` are gone. Needs this Mac version and this iPhone
  build; an older iPhone build gets "A chat needs you" without details, and no Live Activity updates.

## Mac 0.12.3 — 2026-12-28

PR #34. Signed and installed, not notarized. No new iPhone build; the new swipe actions show in build 202612270347.
682 tests passed before the merge. Ending a real `claude` session and a real push are not tested yet.

- **Archive, delete and end terminal chats from the iPhone.** They only had rename. Archive hides a chat until it is used
  again; delete moves its transcript to a backup folder on the Mac; end session stops a `claude` open in a terminal.
- **Set up push in the Mac app** (iPhone › Set up push…): choose the .p8 file, no command and no restart, with a test
  notification. The app now says why push is off, and push failures go in the remote log.

## Mac 0.12.2 — 2026-12-27

PR #32. The Mac app is signed and installed, not notarized. iPhone build 202612270347 was uploaded to TestFlight; the
swipe buttons need it. 682 tests passed before the merge.

- **Swipe buttons work.** Tapping end session, rename, archive, delete, open on mac or stop on a swiped row only closed
  the row. An open shell also stays in one place in the list, instead of jumping between groups as it prints.
- **Chats are listed by when you last used them.** Terminal chats went by their file's date, which changes when Claude
  Code only opens them.
- **Claude's summary of a compacted chat no longer shows as a message**, nor do other notes it writes for itself.

## Mac 0.12.1 — 2026-12-27

PR #30. Signed and installed, not notarized. No new iPhone build. 680 tests passed before the merge.

- **Folders named in a chat open on the iPhone**, with what is in them, also outside the chat's own folder. The home folder
  itself, `~/Library` and secrets stay closed. Needs only the new Mac app.

## Mac 0.12.0 · iPhone 202612261519 — 2026-12-26

PR #27 and PR #28. The Mac app is signed and installed but not notarized (no notary profile on this Mac), so its DMG
isn't for sharing. The iPhone build was uploaded to TestFlight. 678 tests passed on the merged code; pushes to a locked
iPhone weren't tested.

- **One Live Activity, never two.** An activity that had gone stale (12 min without a push) wasn't counted, so opening
  the app started a second one. The app now keeps exactly one, and the Mac sends one remote start, not one every 10 min.
- **The Live Activity keeps updating while the phone is locked.** Activities the Mac starts now ask for an update token
  (iOS 18+), the phone hands its tokens over again on every connection, and chats starting or finishing go out at high
  priority. Needs an APNs key on the Mac; the iPhone section of the Mac app now says so when it is missing.
- **Allow shell commands from the notification** with the app lock on too (the phone must be unlocked).
- **View files on the iPhone.** Tap a file path in a chat, or a Read / Edit / Write row, to open the file: markdown
  rendered, code with line numbers, PDFs, images, Office files and web pages in Quick Look, folders as a list. In a
  terminal session started from the iPhone, `open <file>` opens it on the phone. Needs the new Mac app too. Secrets
  (`.env`, keys, credentials) are never sent. See [the design](superpowers/specs/2026-12-26-view-files.md).

## Mac 0.11.0 · iPhone 202612090521 — 2026-12-09

PR #21 (`release/0.11.0`) and PR #22 (records the version). The Mac app is notarized and installed. Tests were not
re-run for this build, at the user's request; the merge into `main` had 659 passing.

- **Terminal sessions stay open.** "Run command" opens an interactive login shell. Each reply runs the next
  command, ^C stops only the running job, and the session ends on `exit`. The command is optional (just a shell).
- **No recurring Keychain password prompts.** Live usage no longer reads Claude Code's login on a timer. Per CLI
  dir it is off by default, or reads once per click on request.
- **Rename, archive and delete chats from the iPhone**, per agent. Swipe a chat left or right to see its actions.
  Desktop changes wait for the window to close when its UI can't be used. Deleted chats go to `deleted-chats/`.
- **Answers that arrive and failures that explain.** Every failure says what happened, why, and what to do, with
  fallbacks: take over, start in the background, open on the Mac. See [ANSWER-DELIVERY.md](ANSWER-DELIVERY.md).
- **Chat screen for long chats.** No more blank page. Faster scrolling, a ↓ jump-to-end button and a select-text
  sheet.
- **Sub-agents.** Their prompts are detected, named and answerable, they appear as blocks in the chat, and their
  transcripts can be opened.

## Mac 0.10.0 (notarized) · iPhone 202612090350 — 2026-12-09

- Attach photos and files when replying in a chat (PR #19).

## Mac 0.10.1 · iPhone 202612090032 — 2026-12-08

Signed, not notarized.

- Commands run from the iPhone show in the chat list. Their output streams in, replies are typed into the
  window, and ^C stops them (PR #18).

## Mac 0.10.0 · iPhone 202612080517 — 2026-12-08

Signed DMG, not notarized.

- Fewer "answer on the Mac" prompts: a brief hook hold while the phone is away, and the reason is shown (PR #16).
- Attach files and photos when starting a new chat (PR #17).

## Mac 0.9.0 · iPhone 202612071644 — 2026-12-07

- Answer everywhere and live sync, merged into `main` (PR #15). Protocol 5: event-driven updates, a delta socket
  with resume, and optimistic answers.
- Live Activity buddy redesign, and the new-chat keyboard fix.

## Mac 0.8.1 · TestFlight 202612060230 — 2026-12-06

- The Mac stays awake while Claude works.
- The iPhone says why the Mac is offline, with a connection log.
- Fixed answering Terminal prompts from the iPhone.

## Mac 0.8.0 · iPhone 202612052028 — 2026-12-05

- Over-the-air manifest: forced updates and in-app announcements.
- Multi-Mac on the iPhone.

## Mac 0.7.0 · iPhone 202612052001 — 2026-12-05

- New chat v2: account picker per mode, pre-flight check, Start in Terminal, run command.
- Answers from the lock-screen Live Activity, and push actions with the prompt's options.
- Performance pass: the buddy is drawn with CoreGraphics, about 1% CPU when idle.

## Mac 0.6.0 — 2026-12-05

- Relay reconnect watchdog.
- Live 5h / 7d usage.
- Accounts sorted by activity, with hide / show.
- Actions when a chat hits a limit, and the composer hidden when typing can't work.
- Performance pass: 26% → 17% CPU.

## Mac 0.5.0 · iPhone 202612050228 — 2026-12-05

- Answer everywhere: terminal prompts, questions and plan approvals from the iPhone.
- The buddy lists every chat that needs action.

## Mac 0.4.6 — 2026-10-10

- "Send now" on queued phone replies interrupts the turn and sends.

## Mac 0.4.0 and earlier — 2026-09 / 10

- Relay by default, with Tailscale as an option.
- Replies queued while Claude works.
- Faster chat loading, and tool calls folded together.
- Moving chats between windows.
- System health panel.
