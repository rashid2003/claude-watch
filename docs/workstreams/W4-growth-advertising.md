# W4 — Growth and advertising

**Priority P1**, starts the day [W1](W1-website.md) is live and [W2](W2-licensing.md) is enforced.

Owner: unassigned. Last updated: 2026-10-23.

## The honest starting position

Zero users, zero audience, zero email list, a free first-party competitor from Anthropic and a free
third-party one (Omnara). An indie Mac app posted on Hacker News recently reported **~40 downloads
and one $19 sale in six days**, with X driving almost nothing. That is the realistic base rate.
Plan for hundreds, not thousands.

What is in our favour: the audience is concentrated, technical, reachable in a handful of places,
and already spending money on AI coding. The wedge (usage limits) is a daily, visceral pain for
exactly those people.

## Strategy

**Earn the first 100 users by being useful in the places where the pain is discussed, not by
advertising.** Paid ads for a $6/month indie dev tool do not pay back; a CPM of $25–$150 on
developer newsletters needs a conversion rate no new product has. Spend money only after organic
channels show a conversion rate worth multiplying.

Three phases.

### Phase 0 — before launch (2 weeks)

| Do | Detail |
|---|---|
| Fix the story | The site must lead with limits, not with the phone ([W1](W1-website.md)). |
| Build the artefacts | One 45-second screen recording of a chat dying on a limit and being resumed automatically. One of the phone answering a permission prompt from the Lock Screen. One of Buddy. These three clips are the entire marketing asset library and everything else reuses them. |
| Seed the list | A one-field email box on the site ("tell me when it ships"). Even 50 addresses beat zero on launch day. |
| Write the launch post | Rewritten five times. Technical, no adjectives, leads with the problem. |
| Pick the discount code | `LAUNCH40`, 200 redemptions, expires in 14 days. Scarcity that is real. |
| Prepare `/docs` | People who land from HN read the docs before they download. A thin docs page loses them. |

### Phase 1 — launch (1 week)

Ordered by expected value for this specific product.

| # | Channel | How | Expectation |
|---|---|---|---|
| 1 | **Show HN** | Tuesday or Wednesday, ~08:00 Pacific. Title states what it does, no adjectives. First comment is the technical story: reading local JSONL, verifying retries against the transcript, the ciphertext-only relay, why the desktop composer cannot be written to. Answer every comment for 12 hours. | The single highest-variance channel. Most Show HN posts die in the first hour; a hit is worth more than everything else combined. |
| 2 | **r/ClaudeAI, r/ClaudeCode, r/LocalLLaMA, r/macapps** | **Read each subreddit's self-promotion rules first and follow them.** The post that works is not "I built a thing" — it is "here is how I stopped losing work to the 5-hour cap", with the tool mentioned as how. Be present in the subreddit for two weeks *before* posting. | The most concentrated audience that exists for this product. Highest conversion per view of any channel. |
| 3 | **Product Hunt** | A week after HN, not the same day. The value is the permanent page and the backlinks, not the traffic spike. Prepare the gallery, the first comment and a maker video beforehand. | Modest traffic, lasting SEO. |
| 4 | **X / Bluesky** | Post the three clips as native video, individually, over a week. Reply to people complaining about Claude usage limits — there are many, every day, and that reply is the ad. | Low direct conversion, but it is where the clips get found by creators. |
| 5 | **Small Mac and AI-dev YouTubers** | Email ten creators who have covered Claude Code, with a free lifetime licence and a tracked discount code. No money. | One video from a 20 k-subscriber channel outperforms any newsletter slot at this stage. |
| 6 | **Directories** | DevHunt, BetaList, AlternativeTo, Uneed, SaaSHub, Awesome-Claude-Code lists on GitHub. One afternoon, permanent backlinks. | Small but free and durable. |
| 7 | **The competitors' comparison pages** | Vendors write "X vs Y" pages. Make sure Session Watch exists in the conversation (an honest comparison page of our own, and a presence in the roundup posts). | SEO, slow. |

### Phase 2 — after the first 100 users

Only now consider money.

| Channel | Realistic cost | Judgement |
|---|---|---|
| Developer newsletter sponsorships | CPM roughly $25–$150 depending on the list; a flat $350–$500 floor at ~10 k subscribers. Figures vary wildly by source and are not published rate cards. | Try **one** cheap slot with a tracked code before buying a second. |
| Reddit / X ads | Cheap to test, poor for $6/month tools. | Probably skip. |
| Sponsoring a creator properly | $200–$1000 per video. | Best paid option, if a free-licence video already converted. |
| SEO content | Free except time. | **Do this.** See below — it is the highest-return long-term channel. |

### SEO content, which is free and compounding

The searches this audience actually makes are answerable by the product:

- "claude code usage limit reset time"
- "claude 5 hour limit how to resume"
- "run claude code from phone"
- "multiple claude accounts one mac"
- "claude code weekly limit hit"
- "where does claude code store sessions"

Write a genuinely useful article for each — the kind that answers the question completely whether
or not the reader downloads anything — and mention Session Watch once, at the end. Six articles,
one a week. This is the only marketing that keeps working while asleep.

## Measurement

Without telemetry in the apps, the measurable signals are:

| Signal | Source |
|---|---|
| Site traffic and referrers | Cloudflare Web Analytics |
| Downloads per version | R2 / GitHub release counts |
| Trials started, trial→paid | billing worker ([W2](W2-licensing.md)) |
| Active Macs | relay metrics — active rooms ([W3](W3-admin-panel.md) §5) |
| Campaign attribution | one discount code per campaign ([W3](W3-admin-panel.md) §4) |

**Give every single channel its own discount code.** It is the only attribution that survives a
product with no tracking.

## Rules

- Never post the same text in two places.
- Never argue with a critic in public; thank them and fix it.
- Never claim parity with Anthropic's first-party features, and never imply Codex support is as
  good as Claude support when it ships.
- Disclose the affiliation in every subreddit and forum post, every time.

## Open questions

| # | Question | Default |
|---|---|---|
| Q5 | Advertising budget? | **$0 for phase 1.** Revisit after 100 users. |
| — | Who writes the content? | Rashid's voice is already captured in the `social-voice`, `linkedin-post` and `facebook-post` skills — use them, but note that this audience is global/English developers, not the Afghanistan and GCC audiences those skills are tuned for. Set up a separate voice profile for Session Watch. |

## Next tasks

1. Record the three clips.
2. Write the Show HN post and the first comment; have someone tear them apart.
3. Join and read r/ClaudeAI and r/ClaudeCode; be a useful participant for two weeks.
4. Prepare the Product Hunt page.
5. Draft the first two SEO articles.
6. Build the campaign-code table in the admin panel.
7. Launch, in the order above.

## Sources

- [Lessons launching a developer tool on Hacker News vs Product Hunt](https://medium.com/@baristaGeek/lessons-launching-a-developer-tool-on-hacker-news-vs-product-hunt-and-other-channels-27be8784338b)
- [Beyond Product Hunt: a technical launch guide for 2026](https://dev.to/lightningdev123/beyond-product-hunt-a-technical-launch-guide-for-2026-i2j)
- [Product Hunt vs Hacker News: which to launch on (2026)](https://smollaunch.com/compare/product-hunt-vs-hacker-news)
- [First paying customer for my Mac app: $19 after 6 days and ~40 downloads](https://indiehackers.com/post/first-paying-customer-for-my-mac-app-19-after-6-days-and-40-downloads-f36ad2d0d9)
- [Technology & developers newsletter sponsorship rates (2026)](https://www.sponsorpriceiq.com/rates/tech-dev/)
- [Newsletter sponsorship pricing: 2026 rates](https://newsletrix.com/blog/newsletter-sponsorship-pricing-guide)
- [Newsletter sponsorships for developer products (daily.dev)](https://business.daily.dev/resources/newsletter-sponsorships-developer-products/)
