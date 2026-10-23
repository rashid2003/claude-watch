# W5 — Supporting agents other than Claude

**Priority P2.** Defensive, not offensive — it keeps Session Watch in the conversation, it does not
win anything on its own ([competition](../product/04-competitive-landscape.md)).

Owner: unassigned. Last updated: 2026-10-23.

The technical design lives in
[technical/02-agent-adapter-model.md](../technical/02-agent-adapter-model.md). Read it first; this
file is the plan and the judgement.

## Goal

Session Watch watches Codex CLI sessions the way it watches Claude Code sessions — and the
architecture makes the third and fourth agent cheap.

## The order of work, which is not negotiable

1. **Refactor Claude behind `AgentAdapter` with no behaviour change and all tests still green.**
2. Only then, add Codex.
3. Only then, consider Gemini, Cursor, and the rest.

Adding a second agent without the refactor produces two parallel code paths in `WatchCore` and the
product never recovers. The refactor touches most of `WatchCore`, so it lands on `next` on its own,
with every other workstream merged first ([board](README.md#file-collisions)).

## Targets, ranked

| Agent | Verdict |
|---|---|
| **Codex CLI** | **Do this one.** Large user base, already supported by the nearest competitor, local JSONL rollouts under `~/.codex/sessions/` that are readable the same way Claude's are. |
| **Gemini CLI** | **Skip for now.** Checkpointing is off by default, so most installs have nothing to read. Revisit if that changes. |
| **Cursor / Windsurf** | Unresearched. Different shape — an editor, not a CLI. Needs its own investigation before any estimate. |
| **Aider, Amp, others** | Long tail. Only on demand. |

## What Codex support will and will not give the user

| Feature | Claude | Codex (expected) |
|---|---|---|
| See all sessions, live | ✅ | ✅ |
| Read the transcript as it streams | ✅ | ✅ |
| Which sessions are running | ✅ | needs research |
| Reply from the phone | ✅ | probably, via `codex resume` |
| **Usage limits and cap forecast** | ✅ | ❌ **no equivalent of `plan-usage-history.json`** |
| **Auto-retry after a limit reset** | ✅ | ❌ without limits there is nothing to retry on |
| Desktop app automation | ✅ | n/a — no desktop app |
| Move a session between accounts | ✅ | n/a |

**The product's wedge does not transfer.** Codex support is "Session Watch also sees your Codex
sessions", not "Session Watch manages your Codex limits". Market it that way. Promising parity and
delivering a viewer is how a good product gets a bad reputation.

## Known hazards

- **Rollout files are enormous.** A reported 732 MB single file, 170 k records, a 91 GB directory.
  Tail-first reading is mandatory. `TranscriptHistory` already does this and is the right base.
- **Cold rollouts are zstd-compressed** after about a week. Handle `.jsonl.zst`, or treat
  compressed sessions as read-only history and say so.
- **The rollout schema is undocumented and changes.** Pin the behaviour with fixture files in
  `Tests/WatchCoreTests/Fixtures/codex/`, and fail soft on unknown record types — never crash,
  never drop a session because one line did not parse.
- **`CODEX_HOME` relocates everything.** Never hard-code `~/.codex`.
- **There is also a `state_5.sqlite` thread index and a `session_index.jsonl`.** Prefer the files
  Codex itself treats as the source of truth, and do not write to either.

## Open questions

| Question | Default |
|---|---|
| Does Free include one agent or one *account*? | One agent **and** one account on Free; any mix on Pro. |
| Does the phone UI separate agents, or merge them? | **Merge**, with a small glyph per agent. The user thinks in sessions, not vendors. |
| Does the name still work? | Yes — "Session Watch" was chosen to be agent-neutral. This is why. |

## Next tasks

1. Spec the adapter protocol: `docs/specs/2026-mm-dd-agent-adapter-design.md`.
2. Refactor Claude behind it. One PR, no behaviour change, all tests green, `next` to itself.
3. Research Codex on a real install: process detection, resume semantics, prompt handling, token
   accounting. Write what is found into `technical/02-agent-adapter-model.md`.
4. Build the Codex adapter with fixtures and a capability set that honestly reports what is missing.
5. Make every UI surface (Mac, phone, widgets, Buddy, CLI) degrade correctly for a reduced
   capability set.
6. Ship behind a flag, to Next, for a week.

## Done when

A user with Claude and Codex on one Mac sees both in one list, and every control that cannot work
for Codex is visibly disabled with a reason rather than silently broken.
