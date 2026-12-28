import UIKit
import UserNotifications
import WatchProtocol

/// Push setup and the notification actions (Allow / Always / Deny / Continue, approve / keep planning and a
/// question's options run in the background).
enum Notifications {
    enum Category {
        static let prompt = PushCategory.prompt
        static let promptAlways = PushCategory.promptAlways
        static let promptShell = PushCategory.promptShell
        static let promptShellAlways = PushCategory.promptShellAlways
        static let plan = PushCategory.plan
        static let choice = PushCategory.choice
        static let promptOpen = PushCategory.promptOpen
        static let chat = PushCategory.chat
        static let account = PushCategory.account
    }

    enum Action {
        static let allow = "ALLOW"
        static let always = "ALWAYS"
        static let deny = "DENY"
        static let cont = "CONTINUE"
        static let open = "OPEN"
    }

    /// The answer a prompt action stands for; nil for actions that aren't answers.
    static func decision(for action: String) -> PromptDecision? {
        switch action {
        case Action.allow: .allow
        case Action.always: .allowAlways
        case Action.deny: .deny
        default: nil
        }
    }

    /// Allow / Always run without opening the app, so they need the phone unlocked (Face ID or the passcode), like
    /// the Live Activity's buttons. With the app lock on, shell commands get Allow for this one time but no
    /// Always Allow: that one is only given in the app.
    static func registerCategories(appLock: Bool = AppLock.isEnabledSetting) {
        let open = UNNotificationAction(identifier: Action.open, title: "Open", options: [.foreground])
        let allow = UNNotificationAction(identifier: Action.allow, title: "Allow", options: [.authenticationRequired])
        let always = UNNotificationAction(identifier: Action.always, title: "Always Allow",
                                          options: [.authenticationRequired])
        let deny = UNNotificationAction(identifier: Action.deny, title: "Deny", options: [.destructive])
        let cont = UNNotificationAction(identifier: Action.cont, title: "Continue", options: [])
        let approve = UNNotificationAction(identifier: Action.allow, title: "Approve plan", options: [.authenticationRequired])
        let keepPlanning = UNNotificationAction(identifier: Action.deny, title: "Keep planning", options: [])
        let answer = [allow, deny, open], answerAlways = [allow, always, deny, open]
        func category(_ id: String, _ actions: [UNNotificationAction]) -> UNNotificationCategory {
            UNNotificationCategory(identifier: id, actions: actions, intentIdentifiers: [])
        }
        let fixed: Set<UNNotificationCategory> = [
            category(Category.prompt, answer),
            category(Category.promptAlways, answerAlways),
            category(Category.promptShell, answer),
            category(Category.promptShellAlways, appLock ? answer : answerAlways),
            category(Category.plan, [approve, keepPlanning, open]),
            // The notification service swaps in one with a button per option; this is what shows without it.
            category(Category.choice, [open]),
            category(Category.promptOpen, [open]),
            category(Category.chat, [cont, open]),
            category(Category.account, [open]),
        ]
        // Keep the per-question categories the notification service registered, so delivered ones keep their buttons.
        let center = UNUserNotificationCenter.current()
        center.getNotificationCategories { existing in
            let dynamic = existing.filter { $0.identifier.hasPrefix(Category.choice + ".") }
            center.setNotificationCategories(fixed.union(dynamic))
        }
    }

    /// Asks once; registers with APNs whenever notifications are allowed.
    @MainActor
    static func requestAuthorization() async {
        let center = UNUserNotificationCenter.current()
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        let settings = await center.notificationSettings()
        if granted || settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional {
            UIApplication.shared.registerForRemoteNotifications()
        }
    }

    static func hex(_ token: Data) -> String { token.map { String(format: "%02x", $0) }.joined() }

    /// Runs a notification action against the Mac without the UI, inside a background task (`CommandRunner`).
    /// Returns false when it didn't get through; a local notification then says so and opens the chat.
    static func runInBackground(_ c: RemoteCommand, chatId: String?) async -> Bool {
        let task = await BackgroundTask(name: c.label)
        let failure = await CommandRunner.run(c)
        if let failure { await postFailure(c.label, failure, chatId: chatId) }
        await task.end()
        return failure == nil
    }

    /// A Lock Screen answer (an option of a question, approve / keep planning) from a notification's `userInfo`:
    /// the question and labels the Mac put there, read from the Mac when they're missing.
    /// `chatId` / `promptId` as the lists know them (tagged for the Mac that sent the push).
    @discardableResult
    static func answerInBackground(_ answer: QuickAnswer, chatId: String, promptId: String, info: [AnyHashable: Any]) async -> Bool {
        let task = await BackgroundTask(name: "Answer")
        let failure: String?
        let options = (0..<PendingPrompt.maxQuickOptions).compactMap { info["option\($0)"] as? String }
        if case .option = answer, let body = answer.body(question: info["question"] as? String, options: options) {
            failure = await CommandRunner.run(.answer(chatId: chatId, promptId: promptId, decision: body.decision,
                                                      answers: body.answers))
        } else {
            failure = await CommandRunner.answer(chatId: chatId, promptId: promptId, answer)
        }
        if let failure { await postFailure("Answer", failure, chatId: chatId) }
        await task.end()
        return failure == nil
    }

    private static func postFailure(_ label: String, _ why: String, chatId: String?) async {
        ConnectionLog.shared.add("push: \(label.lowercased()) didn't reach the Mac", detail: why, kind: .fail)
        let text = CommandRunner.failureText(label, why)
        await CommandRunner.postFailure(title: text.title, body: text.body, chatId: chatId)
    }

    /// The chat is on screen (`chat` as the lists know it): everything that was about it comes off the Lock Screen.
    static func clear(chat: String) {
        let keys = Keychain.loadAll().map(\.key)
        clear { MacRoute.notification($0, isAbout: chat, keys: keys) }
    }

    /// The app is open: "A chat needs you" without saying which has done its job.
    static func clearPlain() { clear { MacRoute.isPlain(notification: $0) } }

    private static func clear(where matches: @escaping @Sendable ([AnyHashable: Any]) -> Bool) {
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { all in
            let ids = all.filter { matches($0.request.content.userInfo) }.map(\.request.identifier)
            if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
        }
    }

    /// Takes these prompts' notifications off the Lock Screen (the Mac says they were answered elsewhere).
    static func clear(promptIds: Set<String>) async {
        guard !promptIds.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        let ids = await center.deliveredNotifications()
            .filter { ($0.request.content.userInfo["promptId"] as? String).map(promptIds.contains) ?? false }
            .map(\.request.identifier)
        if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
    }
}

/// Keeps the app running while a notification action finishes, and ends cleanly if iOS calls time.
@MainActor
final class BackgroundTask {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in self?.end() }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
