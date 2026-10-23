# W6 — Android app

**Priority P3.** Deferred by decision D4 until billing, admin and growth are working.

Owner: unassigned. Last updated: 2026-10-23.

## Why it is the cheap one

The Mac does all the work. The iPhone app is a client of a documented protocol that is already
built, versioned and tested:

- `Sources/WatchProtocol` is the complete contract — `Snapshot`, `Wire`, `LiveWork`, `LiveLimits`,
  `SystemHealth`, `Drafts`, `BuddyState`.
- The relay already works for any client that can speak WebSocket and do X25519 + ChaCha20-Poly1305.
- Pairing is a QR code with JSON in it.
- Nothing on the Mac is iOS-specific except the APNs sender.

An Android app is a **client rewrite**, not a new product. Estimate: a few weeks for parity with
the current iPhone app, assuming someone who knows Compose.

## Scope

### In

Kotlin + Jetpack Compose, minSdk 29 or 30. Accounts, usage, forecast, retry queue; live chat
reading and replying; queued replies and send-now; permission prompts; stop; new chat; moves;
system health and the machine actions; pairing by QR; direct and relay transport; biometric lock.

### Out of v1

Widgets, the Buddy banner, voice, tablet layouts, Wear OS.

## The three real pieces of work

### 1. Crypto parity

`Sources/WatchProtocol/RelayCrypto.swift` and `RelayPipe.swift` must be reimplemented exactly.
X25519 + ChaCha20-Poly1305, same framing, same key derivation, same nonce discipline. Use
**Tink** or **BouncyCastle**; do not hand-roll.

`Tests/WatchProtocolTests/RelayCryptoTests.swift` holds the Swift-side vectors. **Extract them into
a language-neutral JSON fixture and run it from both test suites.** Without that, the two
implementations will drift and the failure will be an undebuggable "connection closed".

### 2. Push

APNs does not exist on Android. Firebase Cloud Messaging does, and it needs a server key — which
means **the Mac would have to hold an FCM key, or a push relay has to exist**. Options:

| Option | Trade-off |
|---|---|
| Mac holds an FCM server key and posts directly to FCM | Matches the current APNs design exactly (the Mac already sends push itself). Needs an FCM project and a key shipped to every Mac, which is not really a secret any more. |
| A tiny push Worker next to the relay | The Mac posts an opaque, already-encrypted payload; the Worker forwards to FCM. Keeps the key server-side. Adds a component that knows device tokens exist. |
| No push; foreground + WebSocket only | Much worse product — prompts are the main reason the phone matters. |

**Recommendation: the push Worker**, with the notification body encrypted so the Worker forwards
a blob it cannot read (Android can decrypt in a data message handler). Spec it before building.

### 3. Background behaviour

Android's background execution rules are harsher and more fragmented than iOS's. Answering a
permission prompt from a notification within the Doze/background limits, on Samsung and Xiaomi
builds with aggressive killers, is the part that will actually take the time. Budget for it.

## Open questions

| Question | Default |
|---|---|
| Play Store, or sideload/F-Droid? | **Play Store.** Same reasoning as the App Store — a sideloaded APK reads as untrustworthy for a tool that wants machine access. |
| Does Android count against the Pro device limit? | Yes — 5 paired devices total, any mix. |
| Build it, or wait for demand? | **Wait.** Ship a "want Android?" link on the site that records emails. Build when the list justifies it. |

## Next tasks

1. Add the Android interest capture to the site ([W1](W1-website.md)).
2. Extract the relay crypto test vectors into a language-neutral fixture, and make the Swift tests
   read it. Do this now — it is an hour of work and it is the thing most likely to be forgotten.
3. Spec the push path.
4. Then, when demand justifies it: `android/`, pairing + direct transport, relay transport, read-only
   UI, then actions, then push, then prompts.

## Done when

An Android phone can do everything the iPhone app can, except widgets and the Buddy banner.
