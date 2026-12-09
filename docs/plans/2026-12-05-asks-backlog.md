# Asks backlog — 2026-12-05

Everything asked in the 5 Dec session. Batch 1 is built on `feat/answer-everywhere`; the rest is
ordered by what unblocks the most.

## Batch 1 — done on `feat/answer-everywhere` (not committed, not released)

- **Terminal prompts answerable from the iPhone.** Cause of "answer this in the terminal on the
  Mac": the `PermissionRequest` hook was off in every `~/.claude*/settings.json`, so terminal
  prompts went out view-only.
  - Hook is now **on by default** at launch (all config dirs, new ones too) unless turned off in Settings.
  - Fallback for chats started before the hook: the Mac presses the key in Terminal / iTerm2 / tmux
    (`1` = Yes, a digit = that option, Esc = No). Verified live on Claude Code 2.1.337 in tmux.
    "Always" is never keyed: rows 2–3 vary ("always allow access to…", "switch to auto mode").
- **Questions and plans from the iPhone**, terminal and desktop: `AskUserQuestion` options (single,
  multi, typed answer through the hook), `ExitPlanMode` approve / keep planning. Hook and prompt
  tool echo `updatedInput` (+ `answers`); "always" sends Claude Code's own `permission_suggestions`.
  Desktop questions: presses the option buttons via Accessibility (untested against a live window).
- **Buddy**: right-click / menu bar list every chat that needs action, each with Open / open
  elsewhere / Ignore; "Ignore all"; × on the bubble on hover; ignored chats come back when they change.
- **Click target setting** (Buddy settings + right-click menu): terminal chats → their terminal
  tab or Session Watch; Claude app chats → their window or Session Watch. Mac notifications follow it.
  Session Watch scrolls to and highlights the chat; "needs you" rows get ignore buttons.

## Batch 2 — what blocks daily use (built, merged on `feat/answer-everywhere`, Mac 0.6.0 + iOS 202612051536)

Done: relay watchdog + jittered backoff; live usage (OAuth usage API, statusline cache fallback, reasons
shown); `ProfileOrder` everywhere + hide/show accounts (Mac and iPhone); limit actions (other account,
continue at reset, retry, open) + `ComposerPolicy`; perf pass 1 (26% → ~17%) and pass 2 (Core Graphics buddy, process identity cache: ~1% asleep, 0.6% hidden). Mac 0.7.0.


0. **Bug: the Mac doesn't reconnect to the relay after a relay deploy.** Seen 2026-12-05: after
   `wrangler deploy` the Mac had no socket for 100 s+ and only came back on an app restart
   (`Sources/WatchBridge/Relay.swift` receive loop / backoff around line 145). Fix before the next
   relay deploy, and add a watchdog: no pong for N s → reconnect.

1. **Usage "no data" for 5h and 7d on every account** — bug, investigate first.
2. **Accounts sorted by activity everywhere** (home widgets, lists, pickers); not-running and
   months-idle accounts always last.
3. **Remove / re-add accounts** in Session Watch (hide an account without deleting its data; undo).
4. **Hit-limit actions**: more than "continue" (switch account, move chat, wait for reset, retry
   at reset); **hide the composer** whenever typing can't work (limit hit, waiting on a prompt).
5. **Mac app lightweight** — profile CPU/RAM (Monitor scan interval, transcript tails, Dock/menu-bar
   buddy redraw at 12/8 fps, TimelineViews); set a budget and keep it.

## Batch 3 — new chat (built, merged: per-mode account picker, `NewChatPreflight`, Start in Terminal, run command gated OFF; no Mac new-chat screen)

6. **New chat sheet redesign**: account picker instead of every account listed; terminal mode shows
   only terminal (CLI) accounts, desktop mode only Claude app accounts.
7. **Pre-flight check** before starting: account logged in, under its limit, folder exists and trusted,
   app/CLI reachable — say why it can't start before trying.
8. **Open a new terminal and type commands** from Session Watch (Terminal / iTerm2 / tmux).

## Batch 4 — lock screen (built on `feat/lockscreen-actions`, needs a device test)

Done: the Live Activity content state carries the top 3 asks (`LiveAsk`, trimmed to stay under 4 KB) and the
Lock Screen / Dynamic Island show them with Allow / Deny, Approve / Keep planning and option buttons
(`AnswerPromptIntent`, a `LiveActivityIntent` in both targets, pairing read from the shared Keychain group);
anything else gets Open (`sessionwatch://chat/<id>`). Every new prompt is pushed once (`PromptPushLedger`,
collapse id per chat) with Allow/Deny, Approve/Keep planning, or per-option buttons registered by the new
`SessionWatchNotifications` service extension; a silent push clears it once answered elsewhere.

9. **Live Activity lists chats needing action** with Approve / Deny / answer buttons on the lock
   screen (App Intents in the widget extension; content state carries the top prompts).
10. **Push for every needs-action chat while the iPhone app is closed**, with lock-screen actions.
    Permission prompts already carry Allow/Deny actions; check the Mac has an APNs key
    (`claude-watch set-apns-key`) — without it no push is sent at all. Questions need option actions.

## Batch 5 — launch (after the app is done)

11. Landing page, onboarding pages, subscription, policies (privacy, terms, refunds, support).
    Much exists already on `feat/launch-website`, `feat/website-launch-copy`, `feat/licensing`
    (see `docs/HANDOFF.md`).
12. Store submissions: App Store (iPhone), Product Hunt. **Google Play needs an Android app,
    which does not exist** — decide whether to build one.

## Batch 6 — platform (asked later on 5 Dec)

14. **Over-the-air content + forced update**, Mac and iPhone (and Watch):
    - A remote manifest (`/app/v1/manifest.json` on the site/billing worker): minimum supported
      version per platform (below it → blocking "Update now" screen), latest version (soft banner),
      and announcement cards.
    - An announcement shows as a card in the app; tapping it renders the page **inside the app**
      (WKWebView / SwiftUI-rendered content from the manifest), not Safari. Cache, dismiss once seen.
    - Mac: pairs with the planned self-updater (Sparkle-style appcast) from `docs/HANDOFF.md` step 4.
    - App Store rule: OTA may change content, never ship new executable code (guideline 2.5.2).
    - **Built on `feat/ota-update`** (not deployed): `AppManifest` / `UpdatePolicy` / `ManifestLoader` /
      `UpdateCenter` in WatchProtocol, served by the relay at `GET /app/v1/manifest.json` from
      `relay/app/manifest.json` (not the site worker: `swatch.lajward.dev` is the website). Mac: every window gated
      below the minimum, banner + cards in Overview, popover line. iPhone: full-screen cover, banner + cards on the
      chats tab. Watch and the Sparkle-style self-updater still to do.
15. **Apple Watch app**: needs-you list, Allow / Deny / pick an option, accounts and limits at a
    glance, complication. Talks to the iPhone (WatchConnectivity), and straight to the relay when
    the phone is away.
16. **Many Macs × many accounts from every device**: the phone, the Watch and each Mac see and act on
    every paired Mac and its accounts (today a phone pairs to one Mac). Device picker, merged
    needs-you list across Macs.
    - **iPhone: built on `feat/multi-mac`** (needs a device test with two Macs).
      - Pairings are a list in the Keychain (`pairings`); the old single `pairing` item is read as a
        list of one and moved over on first launch, nothing to pair again. The first Mac is still
        written to `pairing`, so an older build keeps working.
      - One `MacLink` (own WebSocket, relay room, status, cache) per Mac, all running at once. The
        store merges their snapshots (`Snapshot.merged`): chats by recency, prompts oldest first,
        accounts in `ProfileOrder` across Macs. Ids of every Mac but the first carry that Mac's tag
        (`MacScope`); commands strip it and go to the tagged Mac (`RemoteCommand.mac`). A phone with
        one Mac sees exactly the ids it saw before.
      - "All Macs / Mac A / Mac B" picker in the status strip (only with 2+ Macs); rows show the
        Mac's name; the Mac tab lists the Macs → each Mac's own screen (health, route, notify, run
        command, rename, remove). "Add a Mac" from the Mac tab; pairing the same Mac again replaces
        its old pairing (by `macId`, else relay room).
      - Pushes carry `deviceId` + `macId`; Live Activities the Mac starts name `deviceId` in their
        attributes; notification and Lock Screen actions route by them (missing → the first Mac).
      - Live Activity and widgets follow the first Mac only (two Macs pushing one activity would
        fight). Every Mac gets the APNs token, so every Mac's prompts notify.
    - Mac: `macId` (stable, `~/Library/Application Support/…/mac-id`) in the QR, pair answer and
      status; `deviceId` / `macId` in pushes.
    - Not yet: a Mac seeing other Macs, the Watch, a merged Live Activity across Macs, the Mac name
      in notification titles, dedupe of one Claude account signed in on two Macs (shows twice).
17. **Two connection routes, both kept**:
    - Local: the Mac app itself (LAN / Tailscale / its own tunnel), never touches our servers.
    - Ours: the existing end-to-end-encrypted relay — free now, a paid tier later.
    - **What exists (checked on `feat/multi-mac`)**: each pairing stores its route (`ConnectVia`:
      relay (default) / auto = relay then direct / direct). Direct tries the Mac's Tailscale / LAN
      hosts from the QR and never opens the relay. Now per Mac, labelled "local only · never our
      relay", plus a "local only" switch on the pairing screen (pairs over the hosts, skips the
      relay, stores `direct`). A Mac paired before the relay shows as local only.
    - Missing: the Mac's own tunnel for "local" outside Tailscale / the LAN (no public endpoint without
      our relay today); the Mac still keeps its relay connection while any phone may use it (turning
      the relay off is a Mac setting); push notifications go through Apple (APNs), not our servers.
    - Before charging: Terms of Service + Privacy Policy + DPA written with a lawyer (limitation of
      liability, no-warranty, E2E means we can't read content, acceptable use, data retention,
      governing law). Not something to draft without one.
18. **SaaS admin dashboard (lightweight)**: downloads (DMG / App Store), installs, daily/monthly
    active Macs and phones, paired devices, relay vs local traffic (bytes and sessions), licences and
    revenue, versions in the wild (feeds the forced-update threshold). Needs anonymous opt-out
    telemetry from the apps — counts only, never chat content. Builds on W3 admin panel + D1 schema.

## Batch 7 — on `main` 2026-12-09 (`release/0.11.0`, not released yet)

Merged: terminal sessions that stay open, no recurring Keychain prompts (live usage off by default / on request;
replaces the timed login reads from batch 2), rename / archive / delete per agent kind with iPhone swipes and queued
edits, answer reliability with explained failures and fallbacks ([ANSWER-DELIVERY.md](../ANSWER-DELIVERY.md)), the long-chat
screen, sub-agents. Still open: listed under "Still open from this batch" in [ROADMAP.md](../ROADMAP.md).

## Later

13. Work with all coding agents, not Claude only (in rashid's todo list).
