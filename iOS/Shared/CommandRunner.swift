import Foundation
import UserNotifications
import WatchProtocol

/// Runs one command against the Mac without any UI: notification actions and Live Activity buttons.
/// The pairing from the Keychain, a POST through `RemoteClient` (its usual relay / direct order), then a wait for
/// the job, all inside `budget` (iOS gives a background action about 30 s).
enum CommandRunner {
    static let budget: Duration = .seconds(25)

    /// Nil when the Mac took it, otherwise why not.
    static func run(_ c: RemoteCommand, budget: Duration = budget) async -> String? {
        let reached = Reached()
        return await withTaskGroup(of: String?.self) { group in
            group.addTask { await send(c, reached) }
            group.addTask {
                try? await Task.sleep(for: budget)
                // Still running once the Mac has the command is fine: it carries on without us.
                return Task.isCancelled || reached.value ? nil : "Your Mac didn't answer in time."
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// A Lock Screen answer to a prompt. With `ask` (the Live Activity's copy) it is sent straight away when that copy
    /// is complete; otherwise, or when it was trimmed, the prompt is read from the Mac first.
    static func answer(chatId: String, promptId: String, _ answer: QuickAnswer, ask: LiveAsk? = nil) async -> String? {
        if let ask, let body = answer.body(for: ask) {
            return await run(.answer(chatId: chatId, promptId: promptId, decision: body.decision, answers: body.answers))
        }
        guard let creds = Keychain.load() else { return "This iPhone isn't paired with a Mac." }
        do {
            let snap = try await RemoteClient(credentials: creds).snapshot()
            guard let p = snap.prompts.first(where: { $0.id == promptId }) else { return nil }   // answered already
            guard let body = answer.body(for: p) else { return "Answer this one in the app." }
            return await run(.answer(chatId: chatId, promptId: promptId, decision: body.decision, answers: body.answers))
        } catch {
            return error.localizedDescription
        }
    }

    /// POST, then re-read the job until it's final. Nil when it went through, otherwise why not.
    private static func send(_ c: RemoteCommand, _ reached: Reached) async -> String? {
        guard let creds = Keychain.load() else { return "This iPhone isn't paired with a Mac." }
        let client = RemoteClient(credentials: creds)
        do {
            var job = try await client.perform(c)
            reached.value = true
            while !job.status.isFinal {
                try await Task.sleep(for: .seconds(1))
                job = try await client.perform(c)   // same requestId: reports the job, doesn't rerun it
            }
            return job.status == .done ? nil : job.reason ?? "The Mac couldn't do it."
        } catch {
            // Losing the Mac while re-reading a job it already took isn't a failure.
            return reached.value || error is CancellationError ? nil : error.localizedDescription
        }
    }

    /// Set once the Mac has accepted the command.
    private final class Reached: @unchecked Sendable {
        private let lock = NSLock()
        private var reached = false
        var value: Bool {
            get { lock.withLock { reached } }
            set { lock.withLock { reached = newValue } }
        }
    }

    /// A local notification saying an action didn't get through; tapping it opens the chat.
    static func postFailure(title: String, body: String, chatId: String?) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.categoryIdentifier = PushCategory.account
        if let chatId { content.userInfo = ["chatId": chatId] }
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(req)
    }
}
