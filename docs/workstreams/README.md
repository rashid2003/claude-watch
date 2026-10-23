# The board

One file per parallel track. Each is written so one agent can own it end to end. Last updated:
2026-10-23.

## Priority

Decision D4: **billing, admin and growth before any new platform.**

| | Workstream | Priority | Blocked by | Can run in parallel with |
|---|---|---|---|---|
| **W2** | [Licensing & entitlements](W2-licensing.md) | **P0 — blocks launch** | Q2 (Stripe account) | W1, W3, W8 |
| **W1** | [Website & launch](W1-website.md) | **P0 — blocks launch** | W2 for the pricing copy; Q1 (domain) | W2, W3 |
| **W3** | [Admin panel & back office](W3-admin-panel.md) | **P1** | W2 data model | W1, W4, W8 |
| **W4** | [Growth & advertising](W4-growth-advertising.md) | **P1** | W1 live, W2 enforced | W3, W8 |
| **W9** | [Support & operations](W9-support-and-ops.md) | **P1** | W1 live | all |
| **W8** | [Feature backlog](W8-feature-backlog.md) | **P2 — continuous** | — | all |
| **W5** | [Agent adapters (Codex, Gemini, …)](W5-agent-adapters.md) | **P2** | refactor first | W6 |
| **W6** | [Android app](W6-android.md) | **P3** | W2 (licence in the wire protocol) | W5 |
| **W7** | [Windows agent](W7-windows.md) | **P3** | W5 refactor strongly recommended first | — |

## File collisions

Before you start, check that nobody else is in your files.

| Workstream | Touches |
|---|---|
| W1 | `website/**` only |
| W2 | `Sources/WatchCore/Licence*` (new), `Sources/WatchBridge/{Server,Auth}.swift`, `Sources/ClaudeWatch/SettingsView.swift`, `Sources/WatchProtocol/{Models,Wire,Versions}.swift`, `billing/**`, `iOS/ClaudeRemote/{RemoteStore,Views/*}.swift` |
| W3 | `admin/**` (new), `billing/src/router.ts` + new admin modules |
| W4 | `docs/`, `website/` copy only — **coordinate with W1** |
| W5 | `Sources/WatchCore/Agents/**` (new) + a refactor that touches most of `WatchCore` — **do not run next to W2 or W8 without agreeing a merge order** |
| W6 | `android/**` (new), `Sources/WatchProtocol` read-only |
| W7 | `windows/**` (new) |
| W8 | scattered — one feature at a time, on its own branch |
| W9 | `docs/`, `website/`, the admin panel's support section |

W5's refactor is the dangerous one. It should land on `next` alone, with everything else merged
first.

## How to pick up a workstream

1. Read [`../AGENTS.md`](../AGENTS.md), [`../STATUS.md`](../STATUS.md) and your workstream file.
2. Check the "Open questions" in your file. If one blocks you, pick the answer you would defend,
   write it down as a decision in your file, and keep going. Do not stall.
3. Branch `feat/<thing>`.
4. For anything bigger than a day: write a dated spec in `docs/specs/` and a dated checkbox plan in
   `docs/plans/`, link both from your workstream file, then execute the plan.
5. Keep the "Current state" and "Next tasks" sections of your workstream file true. That file is
   how the next agent (and rashid) knows where you got to.
