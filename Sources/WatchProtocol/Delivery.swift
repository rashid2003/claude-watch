import Foundation

// Why an action from the phone didn't take effect on the Mac, said once for both sides: the Mac sends `reason` as
// the job's reason (and writes it with `advice` to the remote log); the phone finds the issue again from that text
// and shows what to do now and which other way can still do it (`fallbacks`). Older Macs send other texts: the
// phone then shows their text as it is, with Retry only. See docs/ANSWER-DELIVERY.md for the whole matrix.

/// Another way to get an action done when the usual one failed. Each needs no hands on the Mac.
public enum DeliveryFallback: String, Codable, Sendable, CaseIterable {
    /// Send the same command again (same id: the Mac runs it at most once).
    case retry
    /// End the `claude` running in the Mac's terminal and carry the chat on as a background run driven from the phone,
    /// with the answer as its next message. Its prompts then come to the phone through the prompt tool: no keys,
    /// no window, works with the Mac locked.
    case takeOver
    /// A new chat the Claude window couldn't start: start it as a background run instead (no window needed).
    case startInBackground
    /// Bring the chat up on the Mac's screen, for when someone can get to the Mac.
    case openOnMac
    /// End the `claude` running in the Mac's terminal (a hard stop; the chat stays and can be continued later).
    case endInTerminal

    /// The phone's button label (house style: lowercase).
    public var label: String {
        switch self {
        case .retry: "try again"
        case .takeOver: "continue in background"
        case .startInBackground: "start in background"
        case .openOnMac: "open on mac"
        case .endInTerminal: "end claude in the terminal"
        }
    }

    /// What the fallback does, said before the user commits to it.
    public var explanation: String {
        switch self {
        case .retry: "Sends the same answer again. The Mac does it at most once."
        case .takeOver:
            "Ends the claude running in the Mac's terminal (the window stays open, at its shell) and continues this chat as a "
                + "background run you drive from the phone. Its next prompts come here and need no keys or windows, also with "
                + "the Mac locked. Resume it in a terminal later with claude --resume."
        case .startInBackground: "Starts the chat as a background run on the Mac. No Claude window is needed."
        case .openOnMac: "Opens the chat on the Mac's screen, for when someone is at the Mac."
        case .endInTerminal:
            "Ends the claude running in the Mac's terminal: whatever it was doing stops. Nothing is lost; continue the chat "
                + "later from the phone (it runs in the background) or with claude --resume."
        }
    }
}

/// A failure the phone can explain: what happened and why (`reason`), what to do now and how to avoid it (`advice`),
/// and the fallbacks that still work.
public enum DeliveryIssue: String, Codable, Sendable, CaseIterable {
    /// Terminal.app keys go through System Events, which can't type into a locked or sleeping screen.
    case macLocked
    /// Terminal.app didn't come to the front with the chat's tab, so no key was pressed.
    case terminalNotFront
    /// No Accessibility permission: System Events can't press keys.
    case noAccessibility
    /// The key went in, yet the prompt is still on the terminal's screen.
    case keyIgnored
    /// The prompt isn't on the terminal's screen (answered already, or behind another prompt).
    case promptNotOnScreen
    /// The terminal `claude` process isn't running.
    case terminalClosed
    /// The desktop window's button was pressed, but its prompt is still listed.
    case desktopStillOpen
    /// The desktop window couldn't be driven (locked screen, window not readable, button missing).
    case desktopUnreachable
    /// A new chat opened in the window, but its message box wasn't found.
    case newChatNoMessageBox
    /// The prompt was answered before this answer got there: not a failure.
    case alreadyAnswered
    /// The phone's own backstop: the Mac took the answer but never said whether it closed the prompt.
    case notConfirmed
    /// A stop for a terminal chat whose keys couldn't be pressed.
    case stopFailed
    /// The prompt the phone answered is gone, and the chat waits on a different one now.
    case promptChanged
    /// "Always" was asked for a terminal prompt the hook doesn't hold: the terminal's own dialog can't be told it.
    case alwaysNeedsHook

    public var reason: String {
        switch self {
        case .macLocked:
            "The Mac's screen is locked or asleep, so Session Watch couldn't press the key in Terminal. Nothing was typed."
        case .terminalNotFront:
            "Terminal didn't come to the front with this chat's tab, so no key was pressed (nothing was typed anywhere else)."
        case .noAccessibility:
            "Session Watch has no Accessibility permission on the Mac, so it can't press keys in Terminal."
        case .keyIgnored:
            "The key was pressed in the terminal, but the prompt is still on its screen."
        case .promptNotOnScreen:
            "The prompt isn't showing in the terminal any more."
        case .terminalClosed:
            "This chat's claude isn't running in a terminal any more."
        case .desktopStillOpen:
            "The button was pressed in the Claude window, but the prompt is still showing on the Mac."
        case .desktopUnreachable:
            "Session Watch couldn't reach the prompt in the Claude window."
        case .newChatNoMessageBox:
            "Opened a new chat but couldn't find its message box"
        case .alreadyAnswered:
            "Already answered: on the Mac, in the terminal or by an earlier tap."
        case .notConfirmed:
            "The Mac took the answer but hasn't confirmed the question closed."
        case .stopFailed:
            "Couldn't press Esc in this chat's terminal."
        case .promptChanged:
            "That prompt is gone, and the chat is waiting on a different one now. This answer wasn't used."
        case .alwaysNeedsHook:
            "“Always” can't be given to this terminal prompt: the prompt hook isn't holding it."
        }
    }

    public var advice: String {
        switch self {
        case .macLocked:
            "Continue in background to carry on from here now. Next time: keep the prompt hook on (Session Watch → Settings) "
                + "so answers skip the keyboard, or use iTerm2 or tmux, which take keys while the Mac is locked."
        case .terminalNotFront:
            "Try again. If it keeps happening (another full-screen app or Space in the way), continue in background."
        case .noAccessibility:
            "On the Mac: System Settings → Privacy & Security → Accessibility → Session Watch on. Until then, continue in background."
        case .keyIgnored:
            "The Mac may have been asleep or busy. Try again, or continue in background."
        case .promptNotOnScreen:
            "It was likely answered already, or another prompt is in front of it. Check the chat; if it still waits, continue in background."
        case .terminalClosed:
            "Continue in background to pick the chat up from here."
        case .desktopStillOpen:
            "It may still close: watch the chat. If not, try again; a locked or sleeping Mac can't be clicked, so open it on the Mac when you can."
        case .desktopUnreachable:
            "A locked or sleeping Mac can't be clicked. Try again in a moment, or open the chat on the Mac when you can."
        case .newChatNoMessageBox:
            "The Claude window may be locked or still loading. Start it in background instead: no window needed."
        case .alreadyAnswered:
            "Nothing to do."
        case .notConfirmed:
            "It may still go through: watch the chat. If the question stays, try again or continue in background."
        case .stopFailed:
            "Try again, or end claude in the terminal (a hard stop; the chat stays and can be continued)."
        case .promptChanged:
            "Answer the prompt that is showing now."
        case .alwaysNeedsHook:
            "Allow once instead. For “always” from the phone, keep the prompt hook on (Session Watch → Settings on the Mac)."
        }
    }

    /// What the phone offers, in order. `terminal`: the chat runs in a terminal (take-over only works there).
    public func fallbacks(terminal: Bool) -> [DeliveryFallback] {
        let list: [DeliveryFallback]
        switch self {
        case .macLocked, .noAccessibility, .terminalClosed: list = [.takeOver, .retry]
        case .terminalNotFront, .keyIgnored, .notConfirmed: list = [.retry, .takeOver]
        case .stopFailed: list = [.retry, .endInTerminal]
        case .promptNotOnScreen: list = [.takeOver]
        case .desktopStillOpen, .desktopUnreachable: list = [.retry, .openOnMac]
        case .newChatNoMessageBox: list = [.startInBackground, .retry]
        case .alreadyAnswered, .promptChanged: list = []
        case .alwaysNeedsHook: list = [.takeOver]
        }
        return terminal ? list : list.filter { $0 != .takeOver && $0 != .endInTerminal }
    }

    /// Not a failure: the phone shows it as done.
    public var isBenign: Bool { self == .alreadyAnswered }

    /// The issue behind a reason the Mac sent (its text starts with the issue's reason), nil for any other text.
    public init?(reason: String?) {
        guard let reason, !reason.isEmpty else { return nil }
        // Longest first, so a reason that extends another's text matches itself.
        guard let hit = Self.allCases.sorted(by: { $0.reason.count > $1.reason.count })
            .first(where: { reason.hasPrefix($0.reason) }) else { return nil }
        self = hit
    }

    /// The reason with an extra detail ("… · iTerm2 said: …"), still found again by `init(reason:)`.
    public func reason(detail: String?) -> String {
        guard let detail, !detail.isEmpty else { return reason }
        return reason + " · " + detail
    }

    /// One line for the remote log and notifications: what, why, what now.
    public var fullText: String { advice == "Nothing to do." ? reason : reason + " " + advice }
}

/// The message a background run gets when the phone takes a terminal chat over to answer its prompt: the answer in
/// words, since the run starts after the terminal's dialog is gone.
public enum TakeOverMessage {
    public static let lead = "(From my phone: the terminal couldn't take my answer, so this chat now continues in the background.)"

    public static func text(for p: PendingPrompt, decision: PromptDecision, answers: [String: String]?) -> String {
        let what = p.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let body: String
        if p.isPlan {
            body = decision == .deny ? "Keep planning: don't start on the plan yet. Ask me what to change."
                                     : "I approve the plan. Go ahead with it."
        } else if p.kind == .question {
            if decision == .deny {
                body = "I'm skipping the question. Carry on without it."
            } else if let answers, !answers.isEmpty {
                body = "My answers: " + answers.sorted { $0.key < $1.key }.map { "\($0.key) → \($0.value)" }.joined(separator: "; ")
            } else {
                body = "Carry on."
            }
        } else {
            switch decision {
            case .deny: body = "No: don't run \(p.toolName)\(what.isEmpty ? "" : " (\(what))"). Carry on without it, or ask me another way."
            case .allow, .allowAlways:
                body = "Yes: run \(p.toolName)\(what.isEmpty ? "" : " (\(what))") now. I approve it."
            }
        }
        return lead + " " + body
    }
}

/// `POST /v1/chats/{id}/take-over`: end the `claude` in the chat's terminal and, with `text`, continue the chat as a
/// background run from that message (no text: only end it, a hard stop).
public struct TakeOverBody: Codable, Sendable {
    public var requestId: String
    public var text: String?
    public init(requestId: String = UUID().uuidString, text: String? = nil) { self.requestId = requestId; self.text = text }
}

/// Which of the Mac's prompts an answer from the phone is for. The phone may hold another copy's id: the transcript's
/// (`<chat>/<tool use id>`) while the prompt hook holds the same tool call under its own id, or the hook's after the
/// hook handed the request back to the terminal. Both are the same question, so the answer goes to the copy that is
/// there now; "no longer pending" was said about questions still open.
public enum PromptMatch: Equatable, Sendable {
    case found(PendingPrompt)
    /// Nothing is pending in the chat any more: answered on the Mac, or by an earlier tap.
    case alreadyAnswered
    /// The chat waits on a different tool call now.
    case changed

    /// `toolUse`: the tool call id of a listed prompt (transcript ids carry it; the broker knows its own).
    /// `answeredToolUse`: the tool call the phone's prompt id was for, when known (the broker forgets a prompt once
    /// it's gone, so the phone's id is matched by its transcript form or the caller's memory).
    public static func resolve(promptId: String, chatId: String, prompts: [PendingPrompt],
                               toolUse: (PendingPrompt) -> String?, answeredToolUse: String?) -> PromptMatch {
        if let p = prompts.first(where: { $0.id == promptId }) { return .found(p) }
        let inChat = prompts.filter { $0.chatId == chatId }
        guard !inChat.isEmpty else { return .alreadyAnswered }
        let tool = answeredToolUse ?? transcriptToolUse(promptId, chatId: chatId)
        if let tool, let p = inChat.first(where: { toolUse($0) == tool }) { return .found(p) }
        // Same tool call unknown: the prompt it was for is gone and another one waits.
        return .changed
    }

    /// The tool call id in a transcript prompt id (`<chat>/<tool use id>`, or `<chat>:<tool use id>` from phones).
    public static func transcriptToolUse(_ promptId: String, chatId: String) -> String? {
        for sep in ["/", ":"] where promptId.hasPrefix(chatId + sep) && promptId.count > chatId.count + 1 {
            return String(promptId.dropFirst(chatId.count + 1))
        }
        return nil
    }
}

/// What a take-over does, decided from the chat's state (pure, for tests).
public enum TakeOverPlan: Equatable, Sendable {
    /// End the terminal `claude` (pid), then start the background run if there's text.
    case endThenRun(pid: Int32?, text: String?)
    case refuse(String)

    public static func decide(isTerminalChat: Bool, runningInBackground: Bool, terminalPid: Int32?, text: String?) -> TakeOverPlan {
        guard isTerminalChat else {
            return .refuse("Only chats running in a terminal can be taken over. Reply to this chat instead: it goes in the background")
        }
        let t = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = t?.isEmpty == false ? t : nil
        if runningInBackground {
            return .refuse("This chat already runs in the background from the phone. Answer or reply to it there")
        }
        if terminalPid == nil, body == nil { return .refuse("claude isn't running in a terminal for this chat: nothing to end") }
        return .endThenRun(pid: terminalPid, text: body)
    }
}
