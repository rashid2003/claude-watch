# W8 — Feature backlog

**Priority P2, continuous.** Ideas ranked by value against effort. Nothing here is committed.
Per-branch engineering state lives in [ROADMAP.md](../ROADMAP.md); this is the pool it draws from.

Owner: unassigned. Last updated: 2026-10-23.

## Rules for this list

- An item only moves out of this file when it has a dated spec and plan.
- Anything that only improves the chat-reading experience is **low priority**. That is a treadmill
  owned by Anthropic ([competition](../product/04-competitive-landscape.md)).
- Anything that strengthens limits, multi-account or machine control is **high priority**, because
  that is the moat.

---

## Tier 1 — finish what is half-built

These are already on `next` and need to land, not be designed.

| Item | State |
|---|---|
| Actionable Allow/Deny notifications | 🧪 `feat/actionable-prompts` — needs a real-device pass |
| Drafts follow you | 🧪 `feat/draft-sync` |
| Live Activity offline / asleep / quit | 🧪 `feat/devices-offline`, `feat/live-activity-offline` |
| Live work panel (tool calls, subagents, background shells) | 🧪 `feat/live-work` |
| Open at login | 🧪 `feat/launch-at-login` |
| Terminal chats from every CLI account | 🧪 `feat/multi-cli-accounts` |
| Relay metrics | 🧪 written, token not set, not deployed |

Shipping these is worth more than any new idea below.

---

## Tier 2 — the moat

### Limits and retries

| Idea | Why it matters | Effort |
|---|---|---|
| **Smart account routing** — when starting a chat, pick the account with the most headroom; offer to move a chat off an account about to cap. | The clearest extension of the wedge. Turns a monitor into a scheduler. | M |
| **Retry with context** — instead of a bare `continue`, resume with a short recap of what the chat was doing (`WorkTracker` already knows). | Fixes the real failure mode: a resumed chat that has lost the thread. | M |
| **Scheduled runs** — "start this prompt in folder X when the weekly window resets". | Turns the Mac into an agent scheduler and makes limits a feature rather than a problem. | L |
| **Budget rules** — "never let this account go past 80 % before Friday". | Teams and heavy users. | M |
| **Retry analytics** — hours of work recovered, chats resumed, per week. | Shows the user what they are paying for. Also the best marketing asset there is. | S |

### Multi-account

| Idea | Why | Effort |
|---|---|---|
| **Bulk moves** — move N chats between orgs at once. | Today moves are one at a time and need both windows closed. | M |
| **Account health view** — which account is best to use right now, at a glance. | Natural partner to routing. | S |
| **Per-project account pinning** — this repo always uses this account. | Removes a daily decision. | S |

### The machine

| Idea | Why | Effort |
|---|---|---|
| **Wake-on-demand** — the phone wakes a sleeping Mac before sending a command. | The most common phone failure is "Mac asleep". | M |
| **Agent run history** — what ran overnight, how long, what it touched. | Nobody has this and everyone wants it. | M |
| **Disk forecast** — "at this rate you run out in 3 days". | The forecaster already exists; point it at disk. | S |

---

## Tier 3 — onboarding and trust, which are currently weak

| Idea | Why | Effort |
|---|---|---|
| **A real first-run experience.** Today the app opens into permission prompts with no explanation. Explain Accessibility and Automation *before* asking, show what each unlocks, let the user skip and come back. | This is almost certainly the biggest single conversion loss in the product. | M |
| **Permission health panel** — which permissions are missing and what stops working without each. | Support load reducer. | S |
| **An uninstaller.** | `install.sh` has no counterpart. Trust. | S |
| **In-app update check** (`appcast.json` + a banner). | Users are stuck on whatever they downloaded. | S |
| **Diagnostics export** — one button producing a redacted bundle for a support email. | See [W9](W9-support-and-ops.md). | S |

---

## Tier 4 — nice, later

| Idea | Note |
|---|---|
| macOS widgets and a Control Center item | iOS has widgets; the Mac does not. |
| Apple Watch complication | Omnara has one. Low value, high novelty. |
| Shortcuts / AppleScript support | Power users would build things with it. |
| Voice replies from the phone | Omnara has two-way voice. Evaluate whether anyone actually uses it. |
| A menu-bar-only mode with no main window | Some people want less. |
| Team shared view | Only with the Team tier ([pricing](../product/03-pricing-packaging.md)). |
| Export a chat to Markdown | Trivial, occasionally asked for. |
| Notification digest instead of per-event | For people with many accounts. |

---

## Explicitly rejected

| Idea | Why not |
|---|---|
| Hosting agents in the cloud | A different business with different costs and a worse privacy story. Cosyra does it; let them. |
| A chat UI that tries to match the Claude app | Unwinnable treadmill. |
| Telemetry or crash reporting on by default | Contradicts the entire pitch. Opt-in only, if at all. |
| Browser extension | No clear job. |
| Prompt library / snippets | Every other tool has one; it is not our problem to solve. |
