import Foundation
import WatchProtocol

/// One command for the Mac, encoded once so a resend carries the same `requestId` (the bridge then
/// returns the original job instead of running it twice — which is also how a job's status is re-read).
/// The `requestId` is a ULID (`LiveID`): the same id is the live protocol's `cid`, so a command sent over the socket,
/// over REST or from the Lock Screen is one command to the Mac however often it is resent.
///
/// Ids come as the phone's lists show them, tagged with their Mac when the phone has several (`MacScope`): the path
/// and body carry them as the Mac knows them, and `mac` says which pairing gets the command (nil: the first Mac).
struct RemoteCommand: Sendable {
    let path: String
    let body: Data
    let requestId: String
    /// What the UI shows as pending, e.g. "reply:local_123". Several commands may share a key.
    let key: String
    let label: String
    /// The pairing (`Credentials.key`) the command goes to; nil = the first Mac.
    private(set) var mac: String?
    /// What the phone draws at once while the command travels (ids as the Mac knows them).
    let effect: OutboxEffect

    private init<B: Encodable>(_ path: String, _ body: B, requestId _: String, key: String, label: String,
                               ids: [String?] = [], effect: OutboxEffect = .other) {
        // Every body's `requestId` becomes a fresh ULID, whatever the body type defaulted it to.
        let id = LiveID.make()
        var json = (try? JSONValue(encoding: body)) ?? .object([:])
        if case .object(var o) = json { o["requestId"] = .string(id); json = .object(o) }
        self.path = path
        self.body = (try? json.data()) ?? Data("{}".utf8)
        self.requestId = id
        self.key = key
        self.label = label
        self.mac = ids.lazy.compactMap { $0.flatMap(MacScope.mac) }.first
        self.effect = effect
    }

    /// The same command for the live socket (`cmd`): its `cid` is the `requestId`.
    var liveCommand: LiveCommand {
        LiveCommand(cid: requestId, method: "POST", path: path,
                    body: try? WireCoder.decoder.decode(JSONValue.self, from: body))
    }

    /// The same command for the Mac with this pairing key: for commands without an id of their own (the Mac's
    /// system actions, running a command). Nil keeps the first Mac.
    func on(_ mac: String?) -> RemoteCommand {
        var c = self
        if let mac { c.mac = mac }
        return c
    }

    /// The id as the Mac knows it, percent-encoded for a path segment.
    private static func seg(_ s: String) -> String {
        let s = MacScope.raw(s)
        return s.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? s
    }

    private static func raw(_ s: String) -> String { MacScope.raw(s) }

    /// `attachments`: upload ids (`RemoteStore.upload`) of files sent with the message; `shown` is what the bubble
    /// and "edit" use (the text with the files' names), `text` when nil.
    static func reply(chatId: String, text: String, attachments: [String] = [], shown: String? = nil) -> RemoteCommand {
        let b = ReplyBody(text: text, attachments: attachments.isEmpty ? nil : attachments)
        return .init("/v1/chats/\(seg(chatId))/reply", b, requestId: b.requestId, key: Keys.reply(chatId), label: "Reply", ids: [chatId],
                     effect: .reply(chatId: raw(chatId), text: shown ?? text))
    }

    static func cancelReply(id: String) -> RemoteCommand {
        let b = PlainCommand()
        return .init("/v1/replies/\(seg(id))/cancel", b, requestId: b.requestId, key: Keys.queued(id), label: "Remove", ids: [id])
    }

    static func sendNow(id: String) -> RemoteCommand {
        let b = PlainCommand()
        return .init("/v1/replies/\(seg(id))/send-now", b, requestId: b.requestId, key: Keys.queued(id), label: "Send now", ids: [id])
    }

    static func answer(chatId: String, promptId: String, decision: PromptDecision,
                       answers: [String: String]? = nil) -> RemoteCommand {
        let b = PromptAnswerBody(promptId: raw(promptId), decision: decision, answers: answers)
        let chat = raw(chatId), prompt = raw(promptId)
        // A prompt id `chatId:toolUseId` (protocol 5) names its tool use: a copy of the same question hides with it.
        let toolUse = prompt.hasPrefix(chat + ":") && prompt.count > chat.count + 1 ? String(prompt.dropFirst(chat.count + 1)) : nil
        return .init("/v1/chats/\(seg(chatId))/prompt", b, requestId: b.requestId, key: Keys.prompt(promptId),
                     label: answers != nil ? "Answer" : decision == .deny ? "Deny" : decision == .allowAlways ? "Always allow" : "Allow",
                     ids: [chatId, promptId], effect: .answer(chatId: chat, promptId: prompt, toolUseId: toolUse))
    }

    static func stop(chatId: String) -> RemoteCommand {
        let b = PlainCommand()
        return .init("/v1/chats/\(seg(chatId))/stop", b, requestId: b.requestId, key: Keys.stop(chatId), label: "Stop", ids: [chatId],
                     effect: .stop(chatId: raw(chatId)))
    }

    /// Copies a limited chat to another account (nil: the Mac picks the one with most room) and continues it there.
    static func continueElsewhere(chatId: String, toProfileId: String?) -> RemoteCommand {
        let b = ContinueElsewhereBody(toProfileId: toProfileId.map(raw))
        return .init("/v1/chats/\(seg(chatId))/continue-elsewhere", b, requestId: b.requestId, key: Keys.limit(chatId),
                     label: "Continue on another account", ids: [chatId])
    }

    /// Sends "continue" by itself when the chat's limit resets.
    static func scheduleContinue(chatId: String) -> RemoteCommand {
        let b = ScheduleContinueBody()
        return .init("/v1/chats/\(seg(chatId))/schedule-continue", b, requestId: b.requestId, key: Keys.limit(chatId),
                     label: "Continue at reset", ids: [chatId])
    }

    static func cancelScheduledContinue(chatId: String) -> RemoteCommand {
        let b = PlainCommand()
        return .init("/v1/chats/\(seg(chatId))/schedule-cancel", b, requestId: b.requestId, key: Keys.limit(chatId),
                     label: "Cancel continue at reset", ids: [chatId])
    }

    /// Brings the chat up on the Mac: its terminal (a new one resuming it if none is open) or its Claude window.
    static func openOnMac(chatId: String) -> RemoteCommand {
        let b = PlainCommand()
        return .init("/v1/chats/\(seg(chatId))/open", b, requestId: b.requestId, key: Keys.limit(chatId), label: "Open on Mac", ids: [chatId])
    }

    /// Ends the `claude` in the chat's terminal on the Mac and carries the chat on as a background run with `text`
    /// (nil: only end it). The fallback when keys can't reach the terminal; works with the Mac locked.
    static func takeOver(chatId: String, text: String?) -> RemoteCommand {
        let b = TakeOverBody(text: text)
        return .init("/v1/chats/\(seg(chatId))/take-over", b, requestId: b.requestId, key: Keys.takeOver(chatId),
                     label: text == nil ? "End claude in the terminal" : "Continue in background", ids: [chatId])
    }

    /// `openWindow` (terminal target): a new terminal window on the Mac running `claude`, instead of a background run.
    /// `attachments`: upload ids (`RemoteStore.upload`) of files the chat starts with.
    static func newChat(profileId: String, cwd: String, prompt: String, trust: Bool,
                        target: NewChatTarget = .desktop, openWindow: Bool = false, attachments: [String] = [],
                        model: ModelChoice? = nil) -> RemoteCommand {
        let b = NewChatBody(profileId: raw(profileId), cwd: cwd, prompt: prompt, trust: trust ? true : nil, target: target,
                            openWindow: openWindow ? true : nil, attachments: attachments.isEmpty ? nil : attachments, choice: model)
        return .init("/v1/chats/new", b, requestId: b.requestId, key: Keys.newChat, label: "New chat", ids: [profileId])
    }

    /// Opens a terminal window on the Mac in `cwd` and types `command` (the Mac's Settings must allow it).
    static func runCommand(cwd: String, command: String) -> RemoteCommand {
        let b = RunCommandBody(cwd: cwd, command: command)
        return .init("/v1/terminal/run", b, requestId: b.requestId, key: Keys.runCommand, label: "Run command")
    }

    static func retry(itemId: String) -> RemoteCommand {
        let b = PlainCommand()
        return .init("/v1/queue/\(seg(itemId))/retry", b, requestId: b.requestId, key: Keys.queue(itemId), label: "Retry", ids: [itemId])
    }

    static func cancelRetry(itemId: String) -> RemoteCommand {
        let b = PlainCommand()
        return .init("/v1/queue/\(seg(itemId))/cancel", b, requestId: b.requestId, key: Keys.queue(itemId), label: "Cancel retry", ids: [itemId])
    }

    static func setMode(profileId: String, mode: RetryMode) -> RemoteCommand {
        let b = ModeBody(mode: mode)
        return .init("/v1/accounts/\(seg(profileId))/mode", b, requestId: b.requestId, key: Keys.mode(profileId), label: "Retry mode", ids: [profileId])
    }

    /// Hide an account from Session Watch (nothing is deleted on the Mac), or show it again.
    static func setAccountHidden(key: String, hidden: Bool) -> RemoteCommand {
        let b = AccountVisibilityBody(key: raw(key), hidden: hidden)
        return .init("/v1/accounts/visibility", b, requestId: b.requestId, key: Keys.account(key),
                     label: hidden ? "Hide account" : "Show account", ids: [key])
    }

    static func move(sessionId: String, toLocationId: String) -> RemoteCommand {
        let b = MoveBody(sessionId: raw(sessionId), toLocationId: raw(toLocationId))
        return .init("/v1/moves", b, requestId: b.requestId, key: Keys.moveChat(sessionId), label: "Move", ids: [sessionId, toLocationId])
    }

    static func undoMove(id: String) -> RemoteCommand {
        let b = PlainCommand()
        return .init("/v1/moves/\(seg(id))/undo", b, requestId: b.requestId, key: Keys.move(id), label: "Undo move", ids: [id])
    }

    static func cancelMove(id: String) -> RemoteCommand {
        let b = PlainCommand()
        return .init("/v1/moves/\(seg(id))/cancel", b, requestId: b.requestId, key: Keys.move(id), label: "Cancel move", ids: [id])
    }

    static func quitApp(_ app: AppUsage) -> RemoteCommand {
        let b = QuitAppBody(appId: app.id)
        return .init("/v1/system/apps/quit", b, requestId: b.requestId, key: Keys.app(app.id), label: "Quit \(app.name)")
    }

    static func kill(_ app: AppUsage) -> RemoteCommand {
        let b = KillBody(pid: app.mainPid)
        return .init("/v1/system/processes/kill", b, requestId: b.requestId, key: Keys.app(app.id), label: "Kill \(app.name)")
    }

    static func closeIdleClaude() -> RemoteCommand {
        let b = PlainCommand()
        return .init("/v1/system/claude/close-idle", b, requestId: b.requestId, key: Keys.closeIdle, label: "Close idle Claude")
    }

    static func cleanDisk(_ ids: [String]) -> RemoteCommand {
        let b = CleanBody(targets: ids)
        return .init("/v1/system/disk/clean", b, requestId: b.requestId, key: Keys.clean, label: "Free disk")
    }

    static func setAutoAct(_ on: Bool) -> RemoteCommand {
        let b = AutoActBody(enabled: on)
        return .init("/v1/system/auto", b, requestId: b.requestId, key: Keys.autoAct, label: "Auto-act")
    }

    /// Rename / archive / unarchive / delete a chat, or end / remove a terminal session, as its agent supports
    /// (`SessionInfo.chatActions`).
    static func manageChat(chatId: String, action: ChatAction, title: String? = nil) -> RemoteCommand {
        let b = ManageChatBody(action: action, title: title)
        return .init("/v1/chats/\(seg(chatId))/manage", b, requestId: b.requestId, key: Keys.manage(chatId),
                     label: action.label.capitalized, ids: [chatId])
    }

    /// The buddy's character, on the Mac too.
    static func setBuddy(_ style: BuddyStyle) -> RemoteCommand {
        let b = SetBuddyBody(style: style.rawValue)
        return .init("/v1/buddy", b, requestId: b.requestId, key: Keys.buddy, label: "Buddy")
    }

    /// Runs a chat on another model and / or effort from its next message on.
    static func setModel(chatId: String, choice: ModelChoice) -> RemoteCommand {
        let b = SetModelBody(choice: choice)
        return .init("/v1/chats/\(seg(chatId))/model", b, requestId: b.requestId, key: Keys.model(chatId), label: "Model", ids: [chatId])
    }

    /// Restarts the Claude window a chat's waiting change (`ChatEditNote`) is for, so it runs now.
    static func restartEdit(id: String, chatId: String) -> RemoteCommand {
        let b = PlainCommand()
        return .init("/v1/edits/\(seg(id))/restart", b, requestId: b.requestId, key: Keys.manage(chatId),
                     label: "Restart window", ids: [chatId])
    }

    static func cancelEdit(id: String, chatId: String) -> RemoteCommand {
        let b = PlainCommand()
        return .init("/v1/edits/\(seg(id))/cancel", b, requestId: b.requestId, key: Keys.manage(chatId),
                     label: "Cancel change", ids: [chatId])
    }

    static func restartMoves() -> RemoteCommand {
        let b = PlainCommand()
        return .init("/v1/moves/restart", b, requestId: b.requestId, key: Keys.restart, label: "Restart windows")
    }
}

/// Pending-state keys, so views can ask "is anything for this chat in flight?".
enum Keys {
    static func reply(_ chat: String) -> String { "reply:" + chat }
    static func stop(_ chat: String) -> String { "stop:" + chat }
    static func limit(_ chat: String) -> String { "limit:" + chat }
    static func takeOver(_ chat: String) -> String { "takeover:" + chat }
    static func queued(_ id: String) -> String { "queued:" + id }
    static func prompt(_ id: String) -> String { "prompt:" + id }
    static func queue(_ id: String) -> String { "queue:" + id }
    static func mode(_ profile: String) -> String { "mode:" + profile }
    static func account(_ hideKey: String) -> String { "account:" + hideKey }
    static func moveChat(_ session: String) -> String { "movechat:" + session }
    static func move(_ id: String) -> String { "move:" + id }
    static func model(_ chat: String) -> String { "model:" + chat }
    static func manage(_ chat: String) -> String { "manage:" + chat }
    static let buddy = "buddy"
    static let newChat = "newchat"
    static let runCommand = "runcommand"
    static let restart = "restart"
    static func app(_ id: String) -> String { "app:" + id }
    static let closeIdle = "closeidle"
    static let clean = "clean"
    static let autoAct = "autoact"
}
