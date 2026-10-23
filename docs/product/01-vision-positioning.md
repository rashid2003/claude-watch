# Vision and positioning

Last updated: 2026-10-23.

## What Session Watch is

**A control plane for the AI coding agents running on your own machine.**

Not a chat client. Not a cloud agent host. The agents already run on your Mac — in the Claude
desktop app, in terminals, across several accounts and orgs. Session Watch is the layer that knows
what all of them are doing, keeps them alive through usage limits, and gives you a way to run them
when you are not at the desk.

## What it is not

- **Not another way to talk to Claude.** Anthropic makes that, and it is free.
- **Not a cloud sandbox.** Your code never leaves your machine; there is no container to pay for.
- **Not a usage-cost dashboard.** `ccusage` and a dozen others count tokens for free.

## Who it is for

The product is built for one person and that person is real:

> A developer who runs **several Claude accounts or orgs at once**, keeps **long agent runs going
> for hours**, hits the **5-hour and weekly caps regularly**, and loses real time to runs that died
> on a limit at 2am or are sitting waiting for a permission prompt they never saw.

Secondary: anyone running a Mac as an always-on agent box and wanting to drive it from a phone.

This is a narrow audience and that is the point. The person who runs one Claude session a day does
not need this and will not pay for it. The person running six accounts across two orgs loses an
hour a day without it.

## The wedge — why someone pays

Four things nothing else does together:

1. **Limits are the product.** 5-hour and weekly usage per account, a forecast of when each cap
   lands at the current pace, a warning before it hits, and — the part that actually earns the
   money — **auto-resume of every chat that died on a limit, the moment the limit resets**, through
   UI automation or the CLI, verified against the transcript. Nobody else does this.
2. **Many accounts, one view.** Desktop profiles and terminal config dirs, grouped by real
   account + org, with usage per account and the ability to **move a chat from one account to
   another** when one is capped and another is free.
3. **The Mac itself.** Memory, swap, CPU, thermal and disk, with the ability to quit apps, kill
   processes, close idle Claude windows and free disk — from the phone — plus optional automatic
   action when the machine goes critical. Long agent runs kill Macs; this keeps the box alive.
4. **Local-first with no middleman.** Everything is read from local files. The relay is a dumb pipe
   that only ever sees ciphertext; the key is pinned in the pairing QR. There is no account to
   create and no server that holds your conversations.

Phone access on its own is **not** the wedge — see [04-competitive-landscape.md](04-competitive-landscape.md).
Anthropic ships first-party remote control and at least one competitor gives it away free. Pricing
and marketing must lead with limits, multi-account and machine control, and treat the phone as the
surface those are delivered on.

## Positioning statement

> For developers running multiple AI coding agents on one Mac, Session Watch is the control plane
> that watches every session, survives every usage limit, and puts the whole machine in your
> pocket — without sending a single line of your code to anyone.

## Brand

Decision D5: Session Watch becomes a standalone brand published by **Lajward**.

- Product name: **Session Watch** (deliberately neutral — avoids Anthropic's trademark, and
  survives supporting Codex, Gemini and others).
- Target domain: `sessionwatch.app`. Infrastructure keeps `*.sessionwatch.lajward.co` until moved.
- Apple team: 6W5NJUTUCV. Bundle ids `dev.lajward.SessionWatch` (iOS) and `dev.lajward.ClaudeWatch`
  (Mac) — the Mac bundle id should be renamed to match the brand before the public launch.
- Visual identity already exists and is good: monospace everything, dark `#121212`, clay `#D97757`,
  CLI glyphs (`· ✢ ✳ ✶ ✻ ✽`), lowercase chrome, and the Buddy characters. Keep it. It reads as
  "built by someone who lives in a terminal", which is exactly the audience.

## Three-year shape (direction, not commitment)

| Horizon | Shape |
|---|---|
| Now | Mac + iPhone, Claude only, single user, one machine. |
| +6 months | Agent-agnostic (Codex, Gemini, Cursor), Android, a real paid base. |
| +12 months | Windows agent. Team tier: several machines and several developers under one license, shared visibility. |
| +24 months | The default answer to "I have agents running somewhere and I need to know what they are doing" — regardless of which agent, which machine, which OS. |
