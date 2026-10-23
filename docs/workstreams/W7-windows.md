# W7 — Windows

**Priority P3.** The largest single piece of work in this document. Deferred by decision D4.

Owner: unassigned. Last updated: 2026-10-23.

## What "Windows support" actually means

Two completely different projects, often confused:

| | Project | Size |
|---|---|---|
| **A** | A Windows **agent** — the equivalent of `ClaudeWatch.app`: watches sessions on a Windows PC, serves the bridge, talks to the relay. | Months |
| **B** | A Windows **client** — a desktop app that controls a *Mac* running Session Watch. | Weeks |

They are not the same and B is nearly worthless (someone with a Mac already has the Mac app). This
workstream means **A**.

## Why it is expensive

Almost everything in `Sources/WatchCore` is macOS-specific:

| Capability | On macOS | On Windows |
|---|---|---|
| Reading transcripts | `~/.claude/projects/**/*.jsonl` | `%USERPROFILE%\.claude\projects\…` — **this part ports** |
| Desktop profiles | `~/Library/Application Support/Claude`, `~/Claude-Profiles/*` | different layout; needs research |
| Which sessions run | `ProcessScan` over BSD process APIs and env vars | Windows process APIs; reading another process's environment needs different (and more privileged) calls |
| Driving the Claude desktop app | Accessibility + AppleScript + `claude://` URLs | **No equivalent.** UI Automation (UIA) exists but is a different model, and the Electron app's tree is not guaranteed to expose what is needed. Custom URL schemes work. |
| Terminal injection | iTerm2 / Terminal / tmux via AppleScript | Windows Terminal, PowerShell, WSL — a different mechanism per host, and WSL is a separate Linux filesystem |
| System health | `sysctl`, `host_statistics64`, `proc_*`, thermal state | Performance counters / WMI; thermal is largely unavailable |
| Quit / kill / free disk | macOS APIs, Trash, DerivedData, Homebrew | entirely different targets |
| The app itself | SwiftUI | Swift on Windows is not a realistic UI story. **Rewrite the UI**, probably C#/WinUI or Tauri+Rust. |
| Notarization / signing | Apple notarytool | Authenticode certificate (~$200–400/yr, and an EV cert to avoid SmartScreen warnings) |

### The WSL problem

Claude Code on Windows is commonly run inside WSL, and **WSL has its own `.claude` directory in the
Linux home — it does not use `C:\Users\…\.claude`**. The two environments have separate
configurations. A Windows agent that reads only the Windows-side directory will find nothing for a
large share of users, and one that reads across the WSL boundary has to deal with `\\wsl$\…` paths,
a different process namespace, and per-distro installs.

**Decide this before any code**: Windows-native only, WSL only, or both. "Both" is a different
project again.

## Honest recommendation

Do not start this until:

1. Billing works and there are paying Mac users.
2. The [adapter refactor](W5-agent-adapters.md) has landed, so the platform-specific parts are
   already behind interfaces.
3. There is demand evidence — a waitlist with real numbers, not an assumption.

And when it does start, scope **v1 to the cheap half**: read transcripts, show sessions and usage,
notify, and serve the bridge so the phone works. **No desktop-app automation, no terminal
injection, no auto-retry in UI mode.** CLI-mode retry (`claude --resume -p`) should port, and that
is the valuable half of auto-retry anyway. A read-and-CLI-retry Windows agent is perhaps a third
of the work of a full port and delivers most of the value.

## Open questions

| Question | Default |
|---|---|
| Rewrite or port? | **Rewrite the UI, port the logic.** If the adapter refactor is done well, the readers and the retry engine are the portable part — but Swift on Windows is a liability for a shipping product, so even "port" may mean reimplementing `WatchCore` in Rust or C#. Evaluate honestly before committing. |
| WSL, native, or both? | **Both, eventually; WSL first** if the research shows most Windows Claude Code users are there. |
| Does the Windows agent need its own licence SKU? | No — one Pro licence, 3 machines, any OS. |

## Next tasks

1. Nothing, until the conditions above are met.
2. In the meantime: a "Windows?" interest capture on the site, with the count visible in the admin
   panel. That number decides whether this ever happens.
3. When it does: a research spike first — one week, no code, answering the six questions in
   [the adapter model](../technical/02-agent-adapter-model.md) for Windows, plus the WSL question.
   Write it up as a spec before anyone estimates anything.

## Sources

- [Claude Code — the .claude directory (official docs)](https://code.claude.com/docs/en/claude-directory)
- [Where Claude Code keeps its configuration](https://medium.com/@ddasdocs/where-claude-code-keeps-its-configuration-1c108dde1c20)
