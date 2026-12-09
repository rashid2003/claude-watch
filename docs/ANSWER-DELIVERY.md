# How phone actions reach the Mac, and what happens when they don't

Every important action from the iPhone has a usual path, a check that it worked, and at least one fallback that
needs no hands on the Mac. A failure always says what happened, why, and what to do now (`DeliveryIssue` in
`Sources/WatchProtocol/Delivery.swift`); the phone shows it on the prompt card or in a toast with the fallbacks as
buttons, the Lock Screen / notification path posts it as a notification, and the Mac writes it to
`remote-log.jsonl` with `issue` and `advice`.

## Matrix

| action | usual path | works with Mac locked / asleep | check | fallback (automatic) | fallback (offered / on purpose) |
|---|---|---|---|---|---|
| answer, terminal chat, hook on | prompt hook holds the request; answer returned in-process | yes | hook process gets the reply | — | continue in background, open on mac |
| answer, terminal chat, no hook (iTerm2 / tmux) | key written to the session | yes | prompt gone, else terminal screen read | answer matched to the open copy of the same tool call | continue in background (take-over), open on mac |
| answer, terminal chat, no hook (Terminal.app) | key through System Events, only when the chat's tab is in front | **no** (refused up front, nothing typed) | same | display woken first when asleep and unlocked | continue in background, try again |
| answer, background run (prompt tool) | broker, in-process | yes | — | — | — |
| answer, Claude desktop window | AX click | **no** | prompt gone | — | try again, open on mac |
| reply, terminal chat | paste into the session (tmux / iTerm2 / Terminal `do script`) | yes | — | queued while Claude works | continue in background with the same text |
| reply, desktop / closed terminal | background run (`claude -p --resume`) | yes | job result | queued while Claude works | — |
| stop, terminal chat | Esc into the session | yes | — | — | end claude in the terminal (hard stop, chat kept) |
| stop, background run / desktop | SIGINT / AX click | run: yes, desktop: no | — | — | — |
| new chat, desktop window | AX: new chat + type | **no** | message box found | — | start in background (no window) |
| new chat, terminal | background run or new terminal window | yes | — | — | — |
| continue after limit | `continue` on reset / other account | yes | job result | scheduled continue | continue on another account, open on mac |
| open on mac | front the terminal / window | needs someone at the Mac | — | — | — |

Take-over (`POST /v1/chats/{id}/take-over`, `BridgeCommand.takeOver`): ends the `claude` running in the chat's
terminal (SIGTERM, then SIGKILL), hides its prompts, and continues the chat as a background run whose first message
is the answer in words (`TakeOverMessage`). Its later prompts come to the phone through the prompt tool: no keys,
no windows. Without text it only ends `claude` (the stop fallback). Terminal chats only.

## Causes found (remote log, 12-08 / 12-09)

- 24× "Pressed the key, but the prompt is still showing in the terminal": the Mac waited 10 s for the prompt to
  leave the transcript, but a tool call stays open there until the tool ends, and a press can land seconds late
  (12-09 01:28: failed at 01:28:24, the same prompt done at 01:28:24). Now: 15 s, then the terminal's screen decides.
- 10× "That prompt is no longer pending": the phone held another copy's id (transcript vs prompt hook) of a question
  still open. Now matched by tool call id; "gone" with nothing pending reads as already answered (done).
- Locked / sleeping Mac: Terminal.app keys go through System Events, which a locked screen swallows (or the password
  field gets). Now refused before typing, with take-over offered; the hook holds terminal prompts for up to 4 h
  whenever a phone is paired (it used to hand back after 10 s with the phone out of reach, leaving only keys).
- The phone's own 10 s "still open" timer fired before the Mac had finished checking. Now 45 s, and only a backstop.
- Lock Screen answers looked the prompt up by id only and reported success when the id had changed.
