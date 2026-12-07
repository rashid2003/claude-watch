import ActivityKit
import AppIntents
import Foundation
import WatchProtocol

/// The app's URL scheme: `sessionwatch://chat/<id>` opens a chat.
enum AppLink {
    static let scheme = "sessionwatch"

    static func chat(_ id: String) -> URL {
        var c = URLComponents()
        c.scheme = scheme
        c.host = "chat"
        c.path = "/" + id
        return c.url ?? URL(string: "\(scheme)://")!
    }

    static func chatId(_ url: URL) -> String? {
        guard url.scheme == scheme, url.host() == "chat" else { return nil }
        let id = String(url.path(percentEncoded: false).drop { $0 == "/" })
        return id.isEmpty ? nil : id
    }
}

/// A Live Activity button: Allow / Deny, Approve / Keep planning, or one option of a question.
///
/// In both the app and the widget extension, so the system runs it in the app's process (launched in the background
/// if needed), without opening the app. It sends the same answer the app's prompt card sends, through the pairing in
/// the Keychain, then takes the prompt off the activity until the Mac's next update.
struct AnswerPromptIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Answer a prompt"
    static let description = IntentDescription("Answers a Claude prompt from the Lock Screen.")
    static let isDiscoverable = false
    /// Like the notifications' Allow: a locked phone asks for Face ID / the passcode first, so nobody approves a
    /// command from someone else's Lock Screen.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Chat") var chatId: String
    @Parameter(title: "Prompt") var promptId: String
    /// `QuickAnswer.token`: allow, deny, option:N.
    @Parameter(title: "Answer") var answer: String

    init() {}

    init(_ ask: LiveAsk, _ answer: QuickAnswer) {
        chatId = ask.chat
        promptId = ask.id
        self.answer = answer.token
    }

    func perform() async throws -> some IntentResult {
        guard let quick = QuickAnswer(token: answer) else { return .result() }
        let activities = Activity<LimitsActivityAttributes>.activities
        let owner = activities.first { $0.content.state.asks?.contains { $0.id == promptId } == true }
        let ask = owner?.content.state.asks?.first { $0.id == promptId }
        // The activity's Mac (its attributes name the pairing); older activities and Macs: the first Mac.
        let device = owner?.attributes.deviceId
        let chat = CommandRunner.scoped(chatId, device: device), prompt = CommandRunner.scoped(promptId, device: device)
        if let failure = await CommandRunner.answer(chatId: chat, promptId: prompt, quick, ask: ask) {
            await CommandRunner.postFailure(title: "Your answer didn't reach your Mac",
                                            body: failure + " Open the chat to answer there.", chatId: chat)
            return .result()
        }
        for a in activities {
            let state = a.content.state.answered(promptId)
            guard state != a.content.state else { continue }
            await a.update(ActivityContent(state: state, staleDate: a.content.staleDate,
                                           relevanceScore: state.prompts > 0 ? 100 : 50))
        }
        return .result()
    }
}
