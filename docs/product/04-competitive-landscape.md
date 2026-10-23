# Competitive landscape

Last updated: 2026-10-23. Sources at the bottom; several competitor comparisons are written by the
competitors themselves, so treat their feature and price claims as unverified.

## The honest version

The "control Claude Code from your phone" space is **crowded and partly free**. If Session Watch
launches on that promise it loses. It has to launch on limits, multi-account and machine control.

## Who is in the market

### 1. Anthropic — Claude Code Remote Control (first party)

Connects a local Claude Code session to `claude.ai/code` and the Claude mobile app. Free, built in,
and it will only get better.

**What it does not do:** no view across several accounts or orgs, no desktop-app profiles,
nothing about the Mac's health, no moving chats between accounts.

**It does do auto-resume, and that is a correction to an earlier version of this file.** Claude
Code ships `autoContinueAtUsageLimit`, on by default in interactive sessions on a claude.ai
subscription, since **v2.1.234**. It is narrower than ours — it needs the session kept open, does
not arm itself for a reset more than 24 hours away (so not weekly caps), needs a keypress after the
Mac sleeps more than 30 minutes, is unavailable in background and `-p` runs, does not self-start in
Remote Control sessions, gives up after re-arming twice, and covers one session on one account.
But "nobody else does auto-resume" is dead as a marketing line and anyone on Hacker News will know
it within minutes. See [vision](01-vision-positioning.md) for the replacement wording.

**Risk: high and structural.** Assume Anthropic eventually ships a decent mobile experience for
Claude Code. Any Session Watch feature whose only value is "see your chat on a phone" has a
shelf life. Features tied to *running several accounts on one machine you own* do not, because
Anthropic has no incentive to make multi-account juggling comfortable.

### 2. Omnara — the closest direct competitor

iOS app ("Omnara: Claude & Codex Mobile"), launched via Show HN. Controls Claude Code and Codex
running on your laptop from phone, web, desktop and Apple Watch. Two-way voice. Reported as **free
with unlimited sessions**.

**Implication for pricing:** we cannot charge for phone access alone. Omnara already supports
Codex, which is a reminder that [agent-agnostic](../workstreams/W5-agent-adapters.md) is table
stakes, not a differentiator.

### 3. Cosyra, CodeAgent, Happy, Paseo, amux, HAPI, Claude Remote, Nimbalyst

A long tail of phone/web controllers. Two models:
- **Hosted**: the agent runs in the vendor's cloud container (Cosyra). Different product — you pay
  for compute, your code goes to them.
- **Local bridge**: like Session Watch — the agent runs on your machine. Most are thin.

Nimbalyst also mirrors a desktop kanban board to mobile.

### 4. Usage and cost monitors — ccusage, Claude-Code-Usage-Monitor, ccflare, ccstatusline

Free, open source, widely used. They parse the same local JSONL session logs. `ccusage` has a
statusline mode; `claude-monitor` does burn-rate prediction and pre-limit warnings in a terminal.

**Overlap: real, on the "show me my usage" half.** They are also the proof that this audience
exists and cares. **Gap: they only watch.** None of them act — no retry, no moving chats, no phone,
no machine control. Cost numbers are estimates from token counts and list prices.

### 5. Session boards / orchestrators — Vibe Kanban, Claude Code Board, Kanban Code, Claudine, Agent View

Dispatch tasks to agents, each in its own workspace/branch. Anthropic's built-in **Agent View** is a
tmux session manager that shows active sessions and sends OS notifications. Adjacent, not competing
— they are about *starting* work, Session Watch is about *surviving* it.

### 6. Team observability — Anthropic Console, OpenTelemetry → Grafana/Datadog, Jellyfish

Org-level spend and ROI. Different buyer (engineering manager). Relevant only if Session Watch ever
builds a Team tier, and even then the angle is different.

## Where Session Watch actually stands alone

| Capability | Session Watch | Anthropic RC | Omnara | ccusage et al. |
|---|---|---|---|---|
| Auto-resume chats when the limit resets | **yes, all of them** | one open session only | no | no |
| …for a weekly cap (reset >24 h out) | **yes** | no | no | no |
| …when the chat's process is gone | **yes** | no | no | no |
| …unattended after the Mac slept | **yes** | no, needs a keypress | no | no |
| Cap forecast + pre-cap warning | **yes** | partial | no | some |
| Several accounts/orgs in one view | **yes** | no | no | no |
| Move a chat between accounts | **yes** | no | no | no |
| Watches the Claude **desktop app**, not just the CLI | **yes** | no | no | no |
| Mac health + quit/kill/free-disk, from the phone | **yes** | no | no | no |
| Phone control of a local agent | yes | yes | yes | no |
| Non-Claude agents | no (planned) | n/a | yes | no |
| Price | paid (planned) | free | free | free |

Four of the five rows Session Watch wins are about **owning the machine and the accounts**, not
about the phone.

## What this means for the plan

1. **Lead with limits — but the *right* limits.** Not "we auto-resume" (Claude Code does too, as
   of v2.1.234). The headline is the part it cannot do: **every chat, every account, weekly caps,
   and the ones whose window is already closed.**
2. **A free tier is mandatory.** Competitors are free. A product with no free tier against free
   competitors does not get tried.
3. **Agent-agnostic is defensive, not offensive.** Needed to stay in the conversation
   ([W5](../workstreams/W5-agent-adapters.md)), will not win anything on its own.
4. **Do not try to out-chat the Claude app.** Chat UI parity is a treadmill owned by Anthropic.
   Spend the effort on the control plane.
5. **Watch for the kill shot.** If Anthropic ships multi-account limit management, re-position
   within a month toward machine control + non-Claude agents. Re-read this file every quarter.

## Sources

- [Claude Code — wait for a usage limit to reset (official docs)](https://code.claude.com/docs/en/interactive-mode#wait-for-a-usage-limit-to-reset)
- [Claude Code — manage costs, "when a developer asks about a limit" (official docs)](https://code.claude.com/docs/en/costs)
- [Claude Code Remote Control competitors & alternatives (Product Hunt)](https://www.producthunt.com/products/claude-code-remote-access/alternatives)
- [Omnara: Claude & Codex Mobile (App Store)](https://apps.apple.com/us/app/omnara-claude-codex-mobile/id6748426727)
- [Show HN: Omnara](https://news.ycombinator.com/item?id=44878650)
- [Best phone apps to control coding agents in 2026](https://amux.io/guides/best-phone-apps-for-coding-agents-2026/)
- [Best mobile apps for Claude Code in 2026](https://nimbalyst.com/blog/best-mobile-apps-for-claude-code-2026/)
- [Cosyra vs Omnara](https://cosyra.com/guides/cosyra-vs-omnara.html)
- [5 Claude Code usage dashboards and monitoring tools (2026)](https://www.toriihq.com/articles/five-claude-code-usage-dashboards-and-monitoring-tools)
- [Claude Code usage monitor: ccusage, ccflare, and hooks](https://claudefa.st/blog/tools/monitors/claude-code-usage-monitor)
- [Claude Code usage monitor: 16 tools and the built-in one](https://vibecoding.app/blog/claude-code-usage-monitor)
- [Claude Code Kanban: best session boards (2026)](https://nimbalyst.com/blog/claude-code-session-kanban-organize-ai-agents/)
- [How to monitor Claude Code usage across your engineering team (Jellyfish)](https://jellyfish.co/library/claude-code-monitoring/)
