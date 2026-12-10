# Launch site: remote control first, App Store, legal, SEO/AEO

Date: 2026-12-07. Branch: `feat/website-design-b`. Builds on `2026-12-05-landing-design-b.md` (visual system, real assets, Buddy).

## Decisions (user, 2026-12-07)
- **Positioning:** Session Watch = follow and control your coding-agent sessions from your iPhone. Usage limits are a side detail ("see what your plan reports"). No "every account", no "back the moment the cap resets", no account moving, no auto-resend in marketing.
- **Platforms:** Mac app + iPhone app only. Mac = free download, notarized DMG (not Mac App Store: sandbox blocks Accessibility and reading `~/.claude`). iPhone = App Store.
- **Pricing:** Pro is an in-app subscription in the iPhone app. Site shows **no prices** ("Pricing is shown in the App Store"). Remove Stripe checkout, discount codes, licence-by-email, `pricing.html` tiers, `thanks.html`, `billing.js`.
- **Agents:** Claude Code (CLI) and Claude Code sessions in the Claude desktop app are supported today. Codex and Gemini CLI: "planned", one line, never implied to work. Cursor dropped.
- **Machines:** any Mac you own (laptop, desk Mac, Mac mini in a closet or rack). Linux servers: one roadmap line, "planned".
- **Domain:** `https://swatch.lajward.dev/` (canonical, og:url, sitemap). Contact `hello@lajward.dev`.
- **Download:** Mac DMG at `/downloads/SessionWatch.dmg` (to be uploaded at go-live). iPhone: App Store app not live yet → text "Coming to the App Store", no Apple badge until it is available (Apple marketing rules). Add `TODO(go-live)` comments where the store URL goes.

## What the product actually does (only claim these — Mac 0.9.0 / iPhone 1.0)
- Mac menu-bar app reads Claude Code sessions (`~/.claude`, `CLAUDE_CONFIG_DIR`, `~/.claude-*`) and Claude desktop app Code sessions, locally.
- iPhone: live chat stream, reply, stop, answer permission prompts and questions, approve plans; start a new chat (desktop window, background run, or new terminal); several Macs from one phone; home + lock screen widgets; Live Activity with Allow/Deny; actionable notifications; Face ID lock.
- Connection: end-to-end encrypted relay (X25519 + ChaCha20-Poly1305, key pinned at pairing via QR + 6-digit code), or direct over Tailscale/local network. Mac opens no ports.
- Mac extras: usage per account as the plan reports it, system health (memory, CPU, disk; quit/close idle windows), Buddy.
- Shipped since (0.10.0–0.11.0, claimable): photo/file attachments, terminal sessions that stay open, rename/archive/delete, sub-agent prompts.
- Not shipped (don't claim): Linux/server agent, Codex/Gemini/Cursor, Windows/Android, team plans.

## Compliance rules (from vendor docs, 2026-12-07)
- Never use Claude/Anthropic/OpenAI/Codex/Gemini/Google names or logos as part of our name or to imply affiliation; plain-text compatibility only ("works with Claude Code").
- Never: "beat/avoid limits", "rotate accounts", "unlimited", "24/7 unattended", "runs while you sleep", "share with your team", "sign in with Claude/ChatGPT/Google", "remote desktop", "official", "partner".
- Say: runs on machines you own, signed in to your own account; Session Watch never sees or stores your provider password; it uses the agent CLI you installed.
- Footer + Terms carry the trademark/independence notice (independent product; not affiliated with Anthropic, OpenAI, Google; marks of their owners; your use stays under their terms and plan limits; Session Watch does not raise or bypass any limit; Apple credit line).
- Apple: no badge before availability; never modify the badge; "Session Watch for iPhone and Mac"; no prices that differ from the App Store.

## Pages
`index`, `download`, `docs` (getting started, pairing, terminal sessions, permissions, troubleshooting), `support` (FAQ + contact + security reporting), `privacy` (accurate: no analytics/telemetry, relay sees ciphertext only, push, App Store privacy label, data deletion, contact), `terms` (Mac terms, iPhone via Apple's standard EULA, subscriptions billed by Apple, acceptable use incl. providers' terms, disclaimers, trademark notice), `changelog` (accurate to 0.9.0), `articles/` index + 5 guides, `404.html`.
Remove: `pricing.html` (redirect note not needed; drop links), `thanks.html`, `assets/billing.js`, `assets/terminal.js`.

## Articles (natural, useful, accurate; 700–1200 words each)
1. How to check on Claude Code from your iPhone
2. Approve Claude Code permission prompts from your phone
3. Run Claude Code on a Mac mini and follow it from anywhere
4. How Session Watch keeps your code private (end-to-end encrypted relay)
5. Reading your Claude Code usage: what the 5-hour and weekly numbers mean (descriptive only, links to Anthropic's own docs)

## SEO / AEO
- Per page: unique title + meta description, canonical, og/twitter tags, one h1, logical headings.
- JSON-LD: `SoftwareApplication` (operatingSystem macOS, iOS; offers omitted until prices are live), `Organization`, `FAQPage` on index/support, `Article` + `BreadcrumbList` on articles.
- `sitemap.xml`, `robots.txt` (allow all incl. GPTBot, ClaudeBot, PerplexityBot, Google-Extended), `llms.txt` (plain summary + links), real icon favicons (`favicon.ico`/png, `apple-touch-icon.png` 180, icon 512) from `iOS/ClaudeRemote/Assets.xcassets/AppIcon.appiconset/AppIcon.png`; new `og.png` with the real icon.
- Answer-first copy: FAQ answers start with the direct answer in one sentence.

## Voice
Plain, calm, specific. Short sentences. No hype words (supercharge, seamless, revolutionary, magic), no stacked taglines, no exclamation marks. Remove filler sections and repeated claims.
