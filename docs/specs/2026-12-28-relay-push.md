# Push through the relay

**Date:** 2026-12-28 · **Status:** agreed

## Why

Each Mac used to talk to Apple itself, which needs our APNs key on every customer's Mac. A customer can't make one for
our app, and one shipped inside the app could be taken out of it. So the relay holds the only key.

```
Mac ──(sealed)──▶ relay /v1/push/<macId> ──(our key)──▶ Apple ──▶ iPhone opens it
```

## Who sees what

| | Chat names, commands, limits, Mac name | Push token, time, kind (prompt, chat, …) |
|---|---|---|
| Relay, Apple | no | yes |
| iPhone | yes | yes |

- The iPhone makes a 256-bit key (`PhonePushKey`, Keychain, shared with its widget and notification service) and hands it
  to its Macs in `DeviceRegistration.pushKey`.
- `PushSeal`: zlib, then ChaCha20-Poly1305, with the purpose (note or activity) authenticated.
- **Alerts:** Apple gets the relay's fixed words ("A chat needs you") and the sealed note. The notification service puts
  in the real title, text, category and ids. If it can't, the fixed words stay.
- **Live Activity:** the content state holds only `updated` and `sealed`; the widget opens it when it draws.
- **Collapse ids** are an HMAC, so they don't name the chat. A start's attributes say "Mac"; the real name is sealed.
- The pairing's device id (random) is readable in a Live Activity start, for its buttons.
- An iPhone app without a key gets the fixed words and no Live Activity pushes, never readable content.

## Abuse

- The Mac's room secret is required; 180 pushes a minute per room.
- A Mac can't choose the words of an alert, and has to know a device's push token to reach it.

## Order of release

1. `wrangler secret put APNS_KEY`, deploy the relay, and check a real push gets through (Worker → Apple is the one leg
   the tests replace with a fake).
2. The Mac app and the iPhone build, in either order.
3. The website: `privacy.html`, `support.html`, `index.html`, `llms.txt` and two articles say the Mac sends notifications
   straight to Apple with a readable summary.

With the relay turned off in Settings there are no notifications.
