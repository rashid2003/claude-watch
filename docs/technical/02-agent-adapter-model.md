# The agent adapter model

How Session Watch would stop being Claude-only. This is a design note, not a shipped design — no
code exists yet. It is the technical half of [W5](../workstreams/W5-agent-adapters.md).

Last updated: 2026-10-23.

## What Session Watch actually needs from an agent

Everything the product does reduces to six questions:

| # | Question | Where Claude answers it today |
|---|---|---|
| A1 | Which **installations/accounts** exist on this machine? | `ProfileDiscovery`: `~/Library/Application Support/Claude`, `~/Claude-Profiles/*`, `~/.claude*` config dirs, `.claude.json` |
| A2 | Which **sessions** exist, with title, folder, last activity? | `Readers` + session/project directories |
| A3 | What is in a session — the **transcript**, streaming? | `TranscriptScanner` over `projects/<project>/<session>.jsonl` |
| A4 | Which sessions are **running right now**, under which process? | `ProcessScan` on `claude` processes + `CLAUDE_CODE_HOST_SESSION_ID` etc. |
| A5 | What are the **usage limits** and where are we against them? | `plan-usage-history.json` + token extrapolation |
| A6 | How do I **act** — resume, reply, stop, answer a prompt, start new? | `claude --resume -p`, `claude://` URLs, Accessibility, terminal injection, MCP prompt tool |

An adapter is a type that answers those six. The forecaster, the retry queue, the chat feed, the
phone, the widgets and Buddy all sit above it and do not care which agent they are looking at.

## Proposed shape

```swift
// Sources/WatchCore/Agents/AgentAdapter.swift  (does not exist yet)

public protocol AgentAdapter: Sendable {
    static var id: AgentID { get }            // .claudeDesktop, .claudeCode, .codex, .gemini, …
    static var displayName: String { get }

    func discoverInstallations() async -> [Installation]        // A1
    func sessions(in: Installation) async -> [SessionSummary]   // A2
    func transcript(for: SessionRef) -> TranscriptSource        // A3 (tailing)
    func runningSessions() async -> [RunningSession]            // A4
    func limits(for: Installation) async -> LimitState?         // A5 — optional
    var capabilities: AgentCapabilities { get }                 // what of A6 is possible
    func perform(_ action: AgentAction, on: SessionRef) async throws
}

public struct AgentCapabilities: OptionSet {
    static let resume, reply, stop, answerPrompt, newSession,
               moveSession, readsLimits, desktopWindow: AgentCapabilities
}
```

**The important part is `capabilities`.** Nothing else about Session Watch may assume an agent can
do everything. Codex has no desktop app to automate and no documented per-account cap the way
Claude has; the UI must grey out what an adapter cannot do rather than break.

## What is known about each target

### Claude desktop + Claude Code — shipped

The reference implementation. Everything above exists in `WatchCore`; refactoring it behind the
protocol is the first and largest task of W5, and it should be done **before** adding any second
agent, not after.

### OpenAI Codex CLI — best second target

| Question | What is known (verify against the installed version before coding) |
|---|---|
| A1 | `CODEX_HOME`, default `~/.codex`. Hard-coding `~/.codex` misses relocated installs. |
| A2 | `session_index.jsonl` holds thread names; `state_5.sqlite` is the thread index the resume picker reads; `archived_sessions/` holds archived rollouts. |
| A3 | `~/.codex/sessions/YYYY/MM/DD/rollout-<timestamp>-<uuid>.jsonl`. JSONL, one JSON object per line, in order: prompts, replies, tool calls, command output, token counts. Line 1 is a `session_meta` record. Item types in the Rust source under `codex-rs/protocol`: `ResponseItem`, `EventMsg`, `SessionMeta`, `TurnContext`. **The schema is undocumented and changes.** |
| A3 | Cold rollouts are compressed to `.jsonl.zst` by a background worker (reported as after ~7 days). An adapter must handle zstd, or treat compressed sessions as read-only history. |
| A3 | Rollouts get huge — a reported single file of 732 MB / 170 k records, a directory at 91 GB, caused by repeated compaction records and raw tool output. **Tail-first reading is mandatory**; never read a rollout whole. `TranscriptHistory` already works tail-first and is the right base. |
| A4 | Not researched. Needs the same process-scan approach: find `codex` processes and map them to a rollout. |
| A5 | **Unknown and probably absent.** Codex has no equivalent of `plan-usage-history.json`. Without it, cap forecasting — the product's wedge — does not exist for Codex. Token counts are in the rollout, so a locally-derived burn rate is possible, but not a real cap. |
| A6 | `codex resume` exists. Everything else needs research. There is no desktop app to automate. |

**Honest read: Codex support gets Session Watch into the conversation but delivers a much weaker
product than it does for Claude.** Say so in marketing rather than implying parity.

### Gemini CLI

| Question | What is known |
|---|---|
| A1 | `~/.gemini`. |
| A3 | Conversation history and tool calls are JSON under `~/.gemini/tmp/<project_hash>/checkpoints`; file snapshots in a shadow git repo at `~/.gemini/history/<project_hash>`. Manual `/chat save` checkpoints are under `~/.gemini/tmp/<project_hash>/`. Third-party sources also claim a `chats/` folder — unconfirmed. |
| — | **Checkpointing is off by default** (`general.checkpointing` in `settings.json`). With it off there is nothing to read. That alone makes Gemini a worse target than Codex. |

### Cursor, Windsurf, Aider, Amp, others

Not researched. Each needs the same six questions answered before any estimate is believable.

## Rules for adding an adapter

1. **Refactor first.** No second adapter until Claude is behind the protocol and the tests still pass.
2. **Verify the format on a real install**, in the version the user has. Everything above comes
   from third-party write-ups; all of it is undocumented and all of it moves.
3. **Tail-first, always.** Assume multi-hundred-megabyte transcripts.
4. **Degrade loudly in the UI, never in the data.** A missing capability is a greyed control with
   a reason, not a silent no-op.
5. **One adapter per PR**, with a fixture transcript in `Tests/WatchCoreTests/Fixtures/<agent>/`.
6. **Never write into another agent's state.** Read-only unless there is a documented command.

## Sources

- [Where six AI coding CLIs store your session logs](https://allaboutcoding.ghinda.com/where-ai-coding-clis-store-session-logs/)
- [Where AI coding agents store your session history: the real paths and formats](https://jazzyalex.github.io/agent-sessions/blog/where-agents-store-history/)
- [Codex rollout persistence and replay (DeepWiki, openai/codex)](https://deepwiki.com/openai/codex/3.5.2-rollout-persistence-and-replay)
- [Codex CLI session lifecycle: archive, resume, fork, rollout persistence](https://codex.danielvaughan.com/2026/06/08/codex-cli-session-lifecycle-archive-resume-fork-rollout-persistence-management/)
- [Codex CLI history: view, search and sync it](https://vshulcz.github.io/deja-vu/guide/codex-history.html)
- [openai/codex issue #24948 — session logs grow to 700 MB–2 GB](https://github.com/openai/codex/issues/24948)
- [Gemini CLI checkpointing docs](https://geminicli.com/docs/cli/checkpointing/)
- [Claude Code — the .claude directory](https://code.claude.com/docs/en/claude-directory)
