import Darwin
import Foundation
import WatchProtocol

/// Receives approval requests on a unix socket and holds each one open until the phone answers,
/// it times out, or the asker goes away. Two kinds of askers:
/// - the prompt tool of a headless run (`claude-watch prompt-tool`): a timeout denies;
/// - the terminal prompt hook (`claude-watch prompt-hook`, request has `"hook": true`): a timeout,
///   or no phone to ask (at once when none is paired, after `hookGrace` when one is paired but out of
///   reach), answers `"defer"` so the terminal's own prompt decides.
public final class PromptBroker: @unchecked Sendable {
    public let path: String
    public static let timeout: TimeInterval = 600
    /// Longest a terminal hook request is held, whatever it asks for (`PromptHook.holdWait` plus room).
    public static let hookMaxWait: TimeInterval = 5 * 3600
    private let lock = NSLock()
    private var pending: [String: Entry] = [:]

    /// A request held open: the prompt shown to the phone, the asker's descriptor, and what an answer
    /// needs to echo back (the tool input for questions and plans, the "always" rules for the hook).
    private struct Entry {
        var prompt: PendingPrompt
        var fd: Int32
        var input: [String: Any]?
        var suggestions: [Any]?
        /// The tool call's id (`tool_use_id`), when the asker sent one: the same id the transcript detector sees.
        var toolUseId: String?
    }
    private var listenFD: Int32 = -1
    /// Prompts answered (here, or by the asker hanging up because the terminal answered): the transcript
    /// detector's copy of the same tool call must not come back until the transcript has moved on.
    private var tombstones: [Tombstone] = []
    /// How long a tombstone lasts. Tool use ids are unique, so a long life only costs memory; it covers a tool
    /// that runs a while after it was allowed (its `tool_result` lands only when it finishes).
    public static let tombstoneLife: TimeInterval = 3600
    /// Chat title and profile for a desktop session id.
    public var describe: ((String) -> (title: String, profileId: String)?)?
    /// What to do with a terminal hook request (see `HookHold`). Unset: the hook is told to defer at once.
    public var holdHook: ((_ sessionId: String) -> HookHold)?
    /// How long a `.grace` request waits for a phone it can ask.
    public var hookGrace: TimeInterval = PromptBroker.defaultHookGrace
    /// Covers a phone reconnecting (its backoff starts at 1 s and doubles: 1+2+4 s, then the 8 s step) and a
    /// chat started seconds ago that the Mac hasn't listed yet. Claude Code shows its own dialog while the
    /// hook runs (whichever answers first wins), so the wait never holds up the person at the Mac.
    public static let defaultHookGrace: TimeInterval = 10
    public var onChange: (([PendingPrompt]) -> Void)?

    public init(path: String) { self.path = path }

    /// What to do with a terminal hook request.
    public enum HookHold: Sendable, Equatable {
        /// A phone can be asked: show it and hold the request until the phone or the terminal answers.
        case hold
        /// Nobody to ask (no phone paired, not a terminal chat): the hook defers at once.
        case release
        /// Not yet: a phone is paired but can't be reached right now, or the chat isn't listed yet. The prompt is
        /// shown (and pushed where it can be) and `holdHook` is asked again while it waits: it is held once that
        /// says `.hold`, and handed back to the terminal if it hasn't within `hookGrace`.
        case grace

        /// The answer for a terminal chat's request. `terminalChat`: nil while the chat isn't listed yet (it started
        /// seconds ago); the hook itself leaves desktop and scripted runs alone, so it is most likely one.
        /// A listed terminal chat is held whenever a phone is paired, reachable or not: one out of reach gets the push
        /// and answers from it (or from the app once back), and only a held request takes that answer without keys.
        /// Handing it back after a 10 s grace left every later answer to System Events in Terminal, which a locked or
        /// sleeping Mac swallows. `reachable` is kept for callers; it no longer changes the answer.
        public static func decide(paired: Bool, reachable: Bool, terminalChat: Bool?) -> HookHold {
            guard paired, terminalChat != false else { return .release }
            return terminalChat == true ? .hold : .grace
        }
    }

    public var prompts: [PendingPrompt] { lock.withLock { pending.values.map(\.prompt).sorted { $0.at < $1.at } } }

    /// The tool call a prompt held now or earlier was for (nil: unknown, or the request named none). Kept after the
    /// prompt is gone, so an answer that arrives for a handed-back hook prompt finds the transcript's copy.
    public func toolUseId(promptId: String) -> String? { lock.withLock { pending[promptId]?.toolUseId ?? heldToolUse[promptId] } }
    private var heldToolUse: [String: String] = [:]

    /// An answered prompt: its chat, its tool call (when known) and when it was answered.
    public struct Tombstone: Sendable, Equatable {
        public var chatId: String
        public var toolUseId: String?
        public var at: Date
        /// The broker prompt's own id.
        public var promptId: String
        public init(chatId: String, toolUseId: String?, at: Date, promptId: String) {
            self.chatId = chatId; self.toolUseId = toolUseId; self.at = at; self.promptId = promptId
        }

        /// Whether a prompt found in the transcript (id `<chat>/<tool use id>`) is this answered one. Without a
        /// tool use id, any of the chat's prompts that started before the answer counts (it is that one, or older).
        public func covers(_ p: PendingPrompt) -> Bool {
            guard p.source != .headless, p.chatId == chatId else { return false }
            if let toolUseId { return p.id.hasSuffix("/" + toolUseId) }
            return p.at <= at.addingTimeInterval(1)
        }
    }

    /// Answered prompts still remembered (newest last).
    public func tombstones(now: Date = Date()) -> [Tombstone] {
        lock.withLock {
            tombstones.removeAll { now.timeIntervalSince($0.at) > Self.tombstoneLife }
            return tombstones
        }
    }

    /// Whether a transcript-detected prompt is the copy of one answered through the broker.
    public func isAnswered(_ p: PendingPrompt, now: Date = Date()) -> Bool {
        tombstones(now: now).contains { $0.covers(p) }
    }

    /// Drops what `merge` should hide anymore: copies of answered prompts.
    public func removingAnswered(_ list: [PendingPrompt], now: Date = Date()) -> [PendingPrompt] {
        let t = tombstones(now: now)
        guard !t.isEmpty else { return list }
        return list.filter { p in !t.contains { $0.covers(p) } }
    }

    /// What became of a terminal hook request, remembered (as long as tombstones) so a view-only transcript copy of
    /// the same tool call can say why the phone can't answer it.
    public enum HookOutcome: Sendable, Equatable {
        case held          // in front of the phone now
        case answered      // by the phone, or in the terminal (the hook hung up)
        case noPhone       // handed back at once or after the grace: no phone could be asked
        case timedOut      // the wait ran out
        case handedBack    // the chat moved on or closed, or the app quit
    }
    private var hookLog: [String: (outcome: HookOutcome, at: Date)] = [:]

    /// What became of the hook request for a chat's tool call, if one came.
    public func hookOutcome(chatId: String, toolUseId: String, now: Date = Date()) -> HookOutcome? {
        lock.withLock {
            guard let r = hookLog[chatId + "/" + toolUseId], now.timeIntervalSince(r.at) <= Self.tombstoneLife else { return nil }
            return r.outcome
        }
    }

    /// Under the lock.
    private func log(chatId: String, toolUseId: String?, _ outcome: HookOutcome, now: Date = Date()) {
        guard let toolUseId else { return }
        hookLog[chatId + "/" + toolUseId] = (outcome, now)
        if hookLog.count > 256 { hookLog = hookLog.filter { now.timeIntervalSince($0.value.at) <= Self.tombstoneLife } }
        if hookLog.count > 256, let oldest = hookLog.min(by: { $0.value.at < $1.value.at })?.key { hookLog[oldest] = nil }
    }

    /// How long after a terminal question shows up in its transcript the prompt hook has surely run (it runs as
    /// Claude Code opens its dialog, right after writing the tool call).
    public static let hookLateness: TimeInterval = 5

    /// Why the phone can't answer a terminal chat's question copy (one the terminal can't take by key), from what
    /// the prompt hook saw of it. Nil: nothing to add to the general reason. `hookInstalled`: the hook is in the
    /// chat's Claude Code settings; `age`: how long ago the question showed up.
    public static func hookReason(outcome: HookOutcome?, hookInstalled: Bool, age: TimeInterval) -> String? {
        switch outcome {
        case .noPhone: return ViewOnlyReason.noPhone
        case .timedOut: return ViewOnlyReason.timedOut
        case .held, .answered, .handedBack: return nil
        case nil:
            guard age >= hookLateness else { return nil }
            // Set up, yet it never ran for this chat: Claude Code read the chat's hooks before it was added.
            return hookInstalled ? ViewOnlyReason.beforeHook : ViewOnlyReason.hookOff
        }
    }

    /// Hook prompts have ids starting with this (headless ones with "h-").
    public static let hookPrefix = "k-"
    public static func isHook(_ promptId: String) -> Bool { promptId.hasPrefix(hookPrefix) }

    public func start() throws {
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { close(fd); throw POSIXError(.ENAMETOOLONG) }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, b) in bytes.enumerated() { buf[i] = b }
            buf[bytes.count] = 0
        }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, listen(fd, 16) == 0 else { close(fd); throw POSIXError(.EADDRINUSE) }
        chmod(path, 0o600)
        listenFD = fd
        Thread.detachNewThread { [weak self] in self?.acceptLoop(fd) }
    }

    public func stop() {
        if listenFD >= 0 { close(listenFD); listenFD = -1 }
        for id in lock.withLock({ Array(pending.keys) }) {
            finish(id: id, reply: Self.isHook(id) ? ["decision": "defer"] : ["decision": "deny", "message": "ClaudeWatch quit"],
                   outcome: .handedBack)
        }
        unlink(path)
    }

    private func acceptLoop(_ fd: Int32) {
        while true {
            let c = accept(fd, nil, nil)
            if c < 0 { if errno == EINTR { continue }; return }
            Thread.detachNewThread { [weak self] in self?.serve(c) }
        }
    }

    /// One asker's connection. This thread owns the descriptor: it closes it once the request is
    /// answered (by `finish`), timed out, or the asker hangs up.
    private func serve(_ fd: Int32) {
        defer { close(fd) }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 8192)
        while data.firstIndex(of: 0x0A) == nil {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { return }
            data.append(contentsOf: buf[0..<n])
            if data.count > 1 << 20 { return }
        }
        guard let obj = (try? JSONSerialization.jsonObject(with: data[..<data.firstIndex(of: 0x0A)!])) as? [String: Any],
              let sessionId = obj["sessionId"] as? String else { return }
        let hook = obj["hook"] as? Bool == true
        let toolUseId = (obj["toolUseId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        var hold = hook ? holdHook?(sessionId) ?? .release : .hold
        if hold == .release {
            lock.withLock { log(chatId: sessionId, toolUseId: toolUseId, .noPhone) }
            Self.write(fd, ["decision": "defer"])
            return
        }
        let d = describe?(sessionId)
        let detail = (obj["detail"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let tool = obj["toolName"] as? String ?? "tool"
        let input = obj["input"] as? [String: Any]
        let suggestions = (obj["suggestions"] as? [Any]).flatMap { $0.isEmpty ? nil : $0 }
        let question = Self.isQuestion(tool)
        let questions = tool == "AskUserQuestion" ? input.flatMap(PromptQuestion.parse) : nil
        // A question needs its input echoed back with the answer; one that came without it can't be answered here.
        let answerable = !question || (input != nil && (tool != "AskUserQuestion" || questions != nil))
        // A chat the Mac hasn't listed yet goes by its folder until it is.
        let folder = (obj["cwd"] as? String).map { ($0 as NSString).lastPathComponent }.flatMap { $0.isEmpty || $0 == "/" ? nil : $0 }
        var prompt = PendingPrompt(id: (hook ? Self.hookPrefix : "h-") + UUID().uuidString.prefix(8).lowercased(), chatId: sessionId,
                                   profileId: d?.profileId ?? "", chatTitle: d?.title ?? folder ?? "Chat",
                                   toolName: tool,
                                   summary: obj["summary"] as? String ?? "Run a tool", detail: detail,
                                   source: .headless, kind: question ? .question : .permission, at: Date(),
                                   canAllowAlways: hook && !question && suggestions != nil,
                                   viewOnly: question ? !answerable : nil, questions: questions,
                                   viewOnlyReason: answerable ? nil : ViewOnlyReason.unreadQuestion)
        prompt.agent = (obj["agent"] as? String).flatMap { $0.isEmpty ? nil : $0 }   // asked inside a sub-agent
        lock.withLock {
            pending[prompt.id] = Entry(prompt: prompt, fd: fd, input: input, suggestions: suggestions, toolUseId: toolUseId)
            if let toolUseId {
                if heldToolUse.count > 512 { heldToolUse.removeAll() }
                heldToolUse[prompt.id] = toolUseId
            }
            if hook { log(chatId: sessionId, toolUseId: toolUseId, .held) }
        }
        onChange?(prompts)

        let wait = hook ? min(Self.hookMaxWait, max(1, (obj["wait"] as? NSNumber)?.doubleValue ?? Self.hookMaxWait)) : Self.timeout
        let deadline = Date().addingTimeInterval(wait)
        let graceEnds = Date().addingTimeInterval(min(hookGrace, wait))
        while lock.withLock({ pending[prompt.id] != nil }) {
            if hold == .grace {
                hold = holdHook?(sessionId) ?? .release
                if hold == .hold {
                    // The chat may have been unlisted when the prompt was made: give it its real title now.
                    if let d = describe?(sessionId) { relabel(id: prompt.id, title: d.title, profileId: d.profileId) }
                } else if hold == .release || Date() >= graceEnds {
                    finish(id: prompt.id, reply: ["decision": "defer"], outcome: .noPhone)
                    break
                }
            }
            if Date() >= deadline {
                finish(id: prompt.id, reply: hook ? ["decision": "defer"]
                                                  : ["decision": "deny", "message": "No answer from the phone within 10 minutes"],
                       outcome: .timedOut)
                break
            }
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&p, 1, hold == .grace ? 250 : 500) > 0 else { continue }
            // The asker never sends more than its one line: readable now means it hung up (for the terminal hook:
            // the prompt was answered in the terminal, so its transcript copy is answered too).
            var b: UInt8 = 0
            if read(fd, &b, 1) <= 0, let e = lock.withLock({ pending.removeValue(forKey: prompt.id) }) {
                if hook { lock.withLock { remember(e); log(chatId: e.prompt.chatId, toolUseId: e.toolUseId, .answered) } }
                onChange?(prompts)
            }
        }
    }

    /// Puts a chat's title and profile on a pending prompt (no change: nothing published).
    private func relabel(id: String, title: String, profileId: String) {
        let changed = lock.withLock { () -> Bool in
            guard var e = pending[id], e.prompt.chatTitle != title || e.prompt.profileId != profileId else { return false }
            e.prompt.chatTitle = title
            e.prompt.profileId = profileId
            pending[id] = e
            return true
        }
        if changed { onChange?(prompts) }
    }

    /// Tools that ask the user something rather than ask to run.
    public static func isQuestion(_ tool: String) -> Bool { tool == "AskUserQuestion" || tool == "ExitPlanMode" }

    /// Answers a pending prompt. False if it's gone.
    @discardableResult
    public func answer(id: String, allow: Bool, message: String? = nil) -> Bool {
        var reply: [String: Any] = ["decision": allow ? "allow" : "deny"]
        if let message { reply["message"] = message }
        return finish(id: id, reply: reply, answered: true)
    }

    /// Answers a pending prompt with the phone's decision: questions get their answers, plans their
    /// approval, and "always" the rules Claude Code suggested. Fails with a reason the phone can show.
    public func answer(id: String, decision: PromptDecision, answers: [String: String]?) -> Result<Void, PromptAnswerError> {
        guard let e = lock.withLock({ pending[id] }) else { return .failure(.gone) }
        let reply: [String: Any]
        switch Self.reply(tool: e.prompt.toolName, input: e.input, suggestions: e.suggestions, decision: decision, answers: answers) {
        case .success(let r): reply = r
        case .failure(let err): return .failure(err)
        }
        return finish(id: id, reply: reply, answered: true) ? .success(()) : .failure(.gone)
    }

    public enum PromptAnswerError: Error, Equatable {
        case gone, noAnswers, notAnswerable
        public var message: String {
            switch self {
            case .gone: "Prompt no longer pending"
            case .noAnswers: "Pick an answer first"
            case .notAnswerable: "This question can't be answered from the phone. Answer it on the Mac"
            }
        }
    }

    /// The broker's reply line for a decision (pure, for tests).
    public static func reply(tool: String, input: [String: Any]?, suggestions: [Any]?, decision: PromptDecision,
                             answers: [String: String]?) -> Result<[String: Any], PromptAnswerError> {
        if decision == .deny {
            let message: String
            switch tool {
            case "ExitPlanMode": message = "The user wants you to keep planning. Ask what to change before trying again."
            case "AskUserQuestion": message = "The user skipped this question from their phone."
            default: message = "Denied from the phone"
            }
            return .success(["decision": "deny", "message": message])
        }
        switch tool {
        case "AskUserQuestion":
            guard var input else { return .failure(.notAnswerable) }
            guard let answers, !answers.isEmpty else { return .failure(.noAnswers) }
            input["answers"] = answers
            return .success(["decision": "allow", "updatedInput": input])
        case "ExitPlanMode":
            guard let input else { return .failure(.notAnswerable) }
            return .success(["decision": "allow", "updatedInput": input])
        default:
            var r: [String: Any] = ["decision": "allow"]
            if decision == .allowAlways, let suggestions { r["updatedPermissions"] = suggestions }
            return .success(r)
        }
    }

    /// Marks a chat's transcript prompts up to now as answered (the phone answered by key and the dialog left the
    /// terminal, or the chat was taken over): their copies stay hidden while the tool runs. `toolUseId`: just that one.
    public func tombstone(chatId: String, toolUseId: String?, now: Date = Date()) {
        lock.withLock {
            tombstones.append(Tombstone(chatId: chatId, toolUseId: toolUseId, at: now, promptId: "key-" + (toolUseId ?? chatId)))
            if tombstones.count > 256 { tombstones.removeFirst(tombstones.count - 256) }
        }
    }

    /// Hands a terminal hook prompt back to the terminal (its own prompt decides). False if it's gone.
    @discardableResult
    public func release(id: String) -> Bool { finish(id: id, reply: ["decision": "defer"], outcome: .handedBack) }

    /// Drops the prompts of a chat whose run ended.
    public func clear(chatId: String) {
        let ids = lock.withLock { pending.filter { $0.value.prompt.chatId == chatId }.map(\.key) }
        for id in ids { finish(id: id, reply: Self.isHook(id) ? ["decision": "defer"] : nil, outcome: .handedBack) }
    }

    /// Removes a prompt and writes its reply (nil: none), under the lock so the serving thread
    /// can't close the descriptor mid-write. The serving thread closes it. `answered`: the phone decided it, so
    /// the transcript's copy is tombstoned (a hand-back to the terminal isn't: its own prompt still shows).
    /// `outcome`: why a hook prompt that wasn't answered went back to the terminal.
    @discardableResult
    private func finish(id: String, reply: [String: Any]?, answered: Bool = false, outcome: HookOutcome = .handedBack) -> Bool {
        let done = lock.withLock { () -> Bool in
            guard let entry = pending.removeValue(forKey: id) else { return false }
            if answered { remember(entry) }
            if Self.isHook(id) { log(chatId: entry.prompt.chatId, toolUseId: entry.toolUseId, answered ? .answered : outcome) }
            if let reply { Self.write(entry.fd, reply) }
            shutdown(entry.fd, SHUT_RDWR)
            return true
        }
        if done { onChange?(prompts) }
        return done
    }

    /// Under the lock.
    private func remember(_ e: Entry, now: Date = Date()) {
        tombstones.append(Tombstone(chatId: e.prompt.chatId, toolUseId: e.toolUseId, at: now, promptId: e.prompt.id))
        tombstones.removeAll { now.timeIntervalSince($0.at) > Self.tombstoneLife }
        if tombstones.count > 256 { tombstones.removeFirst(tombstones.count - 256) }
    }

    private static func write(_ fd: Int32, _ obj: [String: Any]) {
        guard var line = try? JSONSerialization.data(withJSONObject: obj) else { return }
        line.append(0x0A)
        _ = line.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, line.count) }
    }
}
