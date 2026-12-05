import Foundation
import UserNotifications
import WatchProtocol

/// Runs one command against the Mac without any UI: notification actions and Live Activity buttons.
/// The pairing from the Keychain (the command's Mac, `RemoteCommand.mac`; the first Mac when it names none), a POST
/// through `RemoteClient` (its usual relay / direct order), then a wait for the job, all inside `budget` (iOS gives a
/// background action about 30 s).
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
        let mac = MacScope.mac(chatId) ?? MacScope.mac(promptId)
        guard let creds = Keychain.load(key: mac) else { return notPaired(mac) }
        do {
            let snap = try await RemoteClient(credentials: creds).snapshot()
            let raw = MacScope.raw(promptId)
            guard let p = snap.prompts.first(where: { $0.id == raw }) else { return nil }   // answered already
            guard let body = answer.body(for: p) else { return "Answer this one in the app." }
            return await run(.answer(chatId: chatId, promptId: promptId, decision: body.decision, answers: body.answers))
        } catch {
            return error.localizedDescription
        }
    }

    /// POST, then re-read the job until it's final. Nil when it went through, otherwise why not.
    private static func send(_ c: RemoteCommand, _ reached: Reached) async -> String? {
        guard let creds = Keychain.load(key: c.mac) else { return notPaired(c.mac) }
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

    private static func notPaired(_ mac: String?) -> String {
        mac == nil ? "This iPhone isn't paired with a Mac." : "This iPhone isn't paired with that Mac any more."
    }

    /// A raw id from a push or a Live Activity, tagged for the Mac with this device id (`PushKey.device`) so the
    /// command built from it goes there. No device (older Macs) is the first Mac.
    static func scoped(_ raw: String, device: String?) -> String {
        MacRoute.scope(raw, device: device, keys: Keychain.loadAll().map(\.key))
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
        // The chat as the lists know it (tagged for a second Mac): opening it doesn't need the device id again.
        if let chatId { content.userInfo = ["chatId": chatId, "scoped": true] }
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(req)
    }
}
