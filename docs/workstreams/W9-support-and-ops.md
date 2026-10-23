# W9 — Support and operations

**Priority P1 from the day the first stranger installs it.** Nothing here exists yet.

Owner: unassigned. Last updated: 2026-10-23.

## Why this is a workstream and not an afterthought

Session Watch asks for Accessibility and Automation permissions, runs UI automation against
another company's Electron app, reads undocumented file formats, and reaches a phone over a relay.
Every one of those breaks in ways the user cannot diagnose. Without a support path, the first
Claude desktop update that changes a window title turns into a wave of one-star reviews and silent
refunds.

## What is needed before launch

### 1. A support address that is read

`hello@lajward.dev` is in the website and the App Store listing. Confirm it exists, that it is
monitored, and that it has an auto-reply stating the response time. One address, not three.

### 2. A diagnostics bundle

One button in Settings → a `.zip` on the Desktop containing: app version, macOS version, which
permissions are granted, profile count (not names), queue state, the last 200 log lines, and the
last 50 `remote-log.jsonl` entries — **with chat titles, folder paths, project names and tokens
redacted**. Show the user the contents before it is written. Without this, every support thread is
twenty questions.

### 3. A troubleshooting page

The known failure modes, each with a cause and a fix:

| Symptom | Usual cause |
|---|---|
| "mac unreachable" on the phone | Relay down, Mac asleep, bridge disabled, or the Simulator (relay never works there) |
| UI retries do nothing | Accessibility not granted, or granted to the wrong binary after a reinstall |
| "Automation → Claude" never asked | TCC database state; needs `tccutil` or a re-grant |
| CLI retries fail | No token for that profile (`claude-watch set-token`), or an expired one |
| Usage shows stale | Claude only samples every ~15 min; everything between is an estimate |
| Chats do not move | Both Claude windows must be closed; it runs on the next close or on Restart now |
| Push never arrives | No APNs key installed on the Mac, or notifications denied on the phone |
| A new Claude desktop version broke something | **The standing risk.** See below. |

### 4. A status page

One static page saying whether the relay and the billing worker are up. The relay already exposes
`/health`. A Cloudflare Worker cron that writes a JSON file is an hour of work and prevents a
hundred "is it down?" emails.

## The standing operational risk

**Session Watch depends on undocumented behaviour of someone else's app.** Claude desktop can
change its window structure, its URL scheme, its file layout or its usage-history format in any
release, and parts of Session Watch will break with no warning and no deprecation notice.

Mitigations, in order of value:

1. **Fail visibly, never silently.** A reader that finds nothing must say "could not read usage
   from Claude 1.2.3 — this is probably a Claude update" rather than showing zero.
2. **Pin and report the Claude version.** The app should know which Claude desktop version it is
   reading and surface it in diagnostics, so a report immediately identifies the trigger.
3. **A canary.** Rashid runs the newest Claude desktop in one profile, before users do.
4. **A fast patch path.** The in-app update check ([W8](W8-feature-backlog.md) tier 3) exists
   partly for this. Without it, a breaking Claude release is unfixable for everyone who has already
   downloaded.

Write this risk into the website's FAQ honestly. Users of a tool like this understand it; being
surprised by it is what makes them angry.

## Routine operations

| Cadence | Task |
|---|---|
| Daily | Read the support inbox. Check relay `/health`. |
| Weekly | Relay metrics review ([W3](W3-admin-panel.md) §5). Failed-payment list. Update [STATUS.md](../STATUS.md). |
| On each Claude desktop release | Run the canary profile; check usage reading, UI retry, prompt detection, chat moves. |
| On each macOS release | Check Accessibility, Automation and the system probes. |
| On each iOS release | Check Live Activity, widgets, notification actions. |
| Monthly | Revenue, churn, refunds. Re-read [competition](../product/04-competitive-landscape.md). |
| Quarterly | Rotate `ADMIN_TOKEN` and `METRICS_TOKEN`. Review what the relay logs. |

## Refund policy

No policy exists. Default: **14 days, no questions, self-served by email.** For a product that can
be broken by someone else's release, a generous refund policy is cheaper than a dispute and much
cheaper than a bad review. State it on `/terms` and on the pricing page.

## Next tasks

1. Confirm the support mailbox and write the auto-reply.
2. Build the diagnostics bundle (spec the redaction carefully — it is the part that can leak).
3. Write the troubleshooting page as part of `/docs` ([W1](W1-website.md)).
4. Stand up the status page.
5. Add the Claude-version reporting and the fail-visibly rule to the readers.
6. Write the refund policy into `/terms`.
