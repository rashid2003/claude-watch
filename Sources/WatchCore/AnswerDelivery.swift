import ApplicationServices
import CoreGraphics
import Foundation
import IOKit.pwr_mgt
import WatchProtocol

/// What the Mac's screen allows right now. Keys typed through System Events (Terminal.app) and clicks in the Claude
/// window need an awake, unlocked screen and Accessibility; iTerm2, tmux and the prompt hook need none of it.
public struct MacScreen: Equatable, Sendable {
    public var locked: Bool
    public var displayAsleep: Bool
    public var accessibility: Bool

    public init(locked: Bool, displayAsleep: Bool, accessibility: Bool) {
        self.locked = locked; self.displayAsleep = displayAsleep; self.accessibility = accessibility
    }

    /// Nothing typed through System Events can land.
    public var blocksKeys: Bool { locked || displayAsleep || !accessibility }

    /// Reads the screen state now.
    @Sendable public static func probe() -> MacScreen {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        let locked = (session?["CGSSessionScreenIsLocked"] as? Bool) ?? false
            || (session?["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue == true
        return MacScreen(locked: locked, displayAsleep: CGDisplayIsAsleep(CGMainDisplayID()) != 0,
                         accessibility: AXIsProcessTrusted())
    }

    /// Wakes a sleeping display the way a key press would (it doesn't unlock anything).
    @Sendable public static func wake() {
        var id: IOPMAssertionID = 0
        IOPMAssertionDeclareUserActivity("Session Watch is answering a prompt from the iPhone" as CFString,
                                         kIOPMUserActiveLocal, &id)
        DispatchQueue.global().asyncAfter(deadline: .now() + 30) { IOPMAssertionRelease(id) }
    }
}

/// Whether to press a key through System Events now.
public enum KeyGate: Equatable, Sendable {
    case press
    /// The display sleeps but the screen isn't locked: wake it, look again, then press.
    case wakeFirst
    /// Pressing can't work: say why instead of typing into nothing (or into the lock screen's password field).
    case refuse(DeliveryIssue)

    public static func decide(_ s: MacScreen) -> KeyGate {
        if !s.accessibility { return .refuse(.noAccessibility) }
        if s.locked { return .refuse(.macLocked) }
        if s.displayAsleep { return .wakeFirst }
        return .press
    }
}

/// How an answer pressed on the Mac (a key in a terminal, a button in the Claude window) turned out.
public enum AnswerVerdict: Equatable, Sendable {
    /// The prompt closed (the tool may still run: its result lands in the transcript when it ends).
    case closed
    case open(DeliveryIssue)

    /// `listed`: the Mac's latest scan still lists the prompt. `onScreen`: a terminal's screen still shows a choice
    /// prompt (nil: unknown, or not a terminal). `viaSystemEvents`: the key went through System Events (Terminal.app).
    public static func decide(listed: Bool, onScreen: Bool?, terminal: Bool, viaSystemEvents: Bool,
                              screen: MacScreen) -> AnswerVerdict {
        if !listed { return .closed }
        // The dialog left the terminal: the key worked. The transcript keeps the tool call open until the tool
        // finishes (a long build: minutes), which used to read as "the prompt is still showing".
        if terminal, onScreen == false { return .closed }
        if terminal { return .open(viaSystemEvents && screen.blocksKeys ? .macLocked : .keyIgnored) }
        return .open(screen.locked || screen.displayAsleep || !screen.accessibility ? .desktopUnreachable : .desktopStillOpen)
    }
}

/// Which way a phone's answer goes on the Mac, in order of preference. Decided before anything is pressed.
public enum AnswerRoute: Equatable, Sendable {
    /// The prompt hook or a background run's prompt tool holds the request: answered in-process, no UI.
    case broker
    /// A key in the chat's terminal.
    case terminalKey(TerminalInjector.PromptKey)
    /// A button in the Claude window.
    case desktopButton
    /// Option buttons (and submit) in the Claude window.
    case desktopQuestion
    /// Nothing on the Mac can give this answer: say why. The phone can still take the chat over (terminal chats).
    case refuse(String)

    public static func decide(prompt: PendingPrompt, terminal: Bool, openInTerminal: Bool, decision: PromptDecision,
                              answers: [String: String]?) -> AnswerRoute {
        if prompt.source == .headless { return .broker }
        if terminal {
            guard openInTerminal else { return .refuse(DeliveryIssue.terminalClosed.reason) }
            guard let key = TerminalInjector.key(for: decision, prompt: prompt, answers: answers) else {
                return .refuse(decision == .allowAlways ? DeliveryIssue.alwaysNeedsHook.reason
                    : "This prompt can't be answered by a key. Continue in background, or answer it in the terminal on the Mac")
            }
            return .terminalKey(key)
        }
        if prompt.kind == .question, !prompt.isPlan, decision != .deny, answers != nil, prompt.questions != nil {
            return .desktopQuestion
        }
        return .desktopButton
    }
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
