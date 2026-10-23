# Active work

Who is working on what, right now. **Read this before you start anything.** The orchestrating
session owns this file — if you are a workstream agent, do not edit it; update your own
`W*.md` file instead and report back.

Last updated: 2026-10-23.

| Workstream | State | Branch / worktree | Owns these files |
|---|---|---|---|
| [W1 — Website](W1-website.md) | 🚧 **in progress** | `feat/website-launch-copy` (worktree) | `website/**` |
| [W2 — Licensing](W2-licensing.md) | ✅ **engine done, wiring left** — awaiting review | `feat/licensing` (4 commits, unmerged) | `Sources/WatchCore/Licence/**`, `billing/**`, `docs/specs/2026-10-23-licensing-design.md`, `docs/plans/2026-10-23-licensing.md` |
| [W4 — Growth](W4-growth-advertising.md) | ✅ **first pass done** — awaiting review | `feat/growth-assets` (2 commits, 10 files, unmerged) | `docs/marketing/**` |
| [W3 — Admin panel](W3-admin-panel.md) | ▶ **unblocked** — schema is `billing/migrations/0001_init.sql` plus the W2 spec | — | — |
| [W5 — Agent adapters](W5-agent-adapters.md) | ⏸ not started | — | — |
| [W6 — Android](W6-android.md) | ⏸ deferred (D4) | — | — |
| [W7 — Windows](W7-windows.md) | ⏸ deferred (D4) | — | — |
| [W8 — Feature backlog](W8-feature-backlog.md) | ⏸ not started — tier 1 (`next` branches) is the first thing to pick up | — | — |
| [W9 — Support & ops](W9-support-and-ops.md) | ⏸ not started | — | — |

## Rules while parallel work is running

1. **Stay inside the files your workstream owns.** If you need a file another workstream owns,
   stop and say so in your report rather than editing it.
2. **Leave your workstream file true.** Before you finish, update its "Current state" and
   "Next tasks" so the next agent is not guessing.
3. **Record decisions where they belong.** A product or business decision goes in
   [`../STATUS.md`](../STATUS.md) under "Decisions taken" — report it, do not edit that file
   yourself while parallel work is running.
4. **Do not merge to `main` or `next`.** Leave your branch for review.

## Log

| Date | Event |
|---|---|
| 2026-10-23 | Documentation set written. W1, W2, W4 dispatched in parallel worktrees. |
| 2026-10-23 | **W4 delivered.** `docs/marketing/`: Show HN + hard-question answers, Reddit (rules researched via archive — Reddit itself is network-blocked here), Product Hunt, clip scripts, campaign codes, 10 creators, 6 SEO outlines with 2 written. |
| 2026-10-23 | **Positioning corrected.** W4's research found Claude Code ships `autoContinueAtUsageLimit` on by default since v2.1.234. Verified against Anthropic's docs. `product/01-vision-positioning.md` and `product/04-competitive-landscape.md` fixed; W1 messaged mid-flight to stop it shipping the false claim. |
| 2026-10-23 | **W2 delivered the engine.** billing on D1 (52 tests), ed25519 licence tokens, activate/deactivate, `GET /v1/license/:email` leak closed, processor behind an interface, new prices. `WatchCore/Licence` with 27 tests. Verified independently: 303 Swift tests, 0 failures. Enforcement call sites (tasks 9–11) are NOT done. |
| 2026-10-23 | **W3 unblocked** by the D1 schema. |
| 2026-10-23 | **r/LocalLLaMA dropped** from the launch plan — its showcase thread bars closed-source commercial projects on sight. |
