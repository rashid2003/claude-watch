# Session Watch documentation

Everything about the product, the system, and the work that is planned. Written so that a fresh
agent (or person) can pick up one file and start working without reading the others.

Last updated: 2026-10-23 · Mac app 0.4.7 · wire protocol 2 · licensing built in `WatchCore/Licence`, not yet wired into the apps.

## Start here

| If you are… | Read |
|---|---|
| New to the product | [product/01-vision-positioning.md](product/01-vision-positioning.md), then [STATUS.md](STATUS.md) |
| About to write code | [AGENTS.md](AGENTS.md) + [technical/01-architecture.md](technical/01-architecture.md) |
| Picking up a task | [workstreams/README.md](workstreams/README.md) — the board |
| Deploying or releasing | [technical/03-build-release-deploy.md](technical/03-build-release-deploy.md) |
| Looking for a secret, domain or account | [technical/04-environments-and-secrets.md](technical/04-environments-and-secrets.md) |

## Map

```
docs/
├── README.md                     ← you are here
├── STATUS.md                     ← what exists, what is in flight, what is decided, what is open
├── AGENTS.md                     ← rules for agents working in this repo
├── ROADMAP.md                    ← engineering feature roadmap (per-branch, kept by the dev loop)
├── product/
│   ├── 01-vision-positioning.md  ← what this is, who buys it, why it wins
│   ├── 02-product-spec.md        ← every feature that exists today, in detail
│   ├── 03-pricing-packaging.md   ← Free / Pro / Team, trial, what is gated where
│   └── 04-competitive-landscape.md
├── technical/
│   ├── 01-architecture.md        ← Mac, iPhone, relay, billing, website; data flow; wire protocol
│   ├── 02-agent-adapter-model.md ← how Session Watch reads an agent, and how to add a new one
│   ├── 03-build-release-deploy.md
│   └── 04-environments-and-secrets.md
├── workstreams/
│   ├── README.md                 ← the board: priority, owner, dependencies
│   ├── W1-website.md
│   ├── W2-licensing.md
│   ├── W3-admin-panel.md
│   ├── W4-growth-advertising.md
│   ├── W5-agent-adapters.md
│   ├── W6-android.md
│   ├── W7-windows.md
│   ├── W8-feature-backlog.md
│   └── W9-support-and-ops.md
├── plans/                        ← dated implementation plans (checkbox format, for executing-plans)
└── specs/                        ← dated design docs, one per shipped feature
```

## The difference between plans, specs and workstreams

- **specs/** — a dated design for one feature. Written before building it, kept afterwards as the
  record of why it works that way. Never edited to describe something else.
- **plans/** — a dated, checkboxed task list for building one feature. Consumed by
  `superpowers:executing-plans` or `superpowers:subagent-driven-development`. Disposable once done.
- **workstreams/** — living documents. One per parallel track of work. They hold the goal, the
  current state, the decisions, the open questions and the next tasks. A workstream spawns
  specs and plans; it does not replace them.

When you start a real piece of build work from a workstream, write a spec in `specs/` and a plan in
`plans/` first, both dated, and link them from the workstream file.
