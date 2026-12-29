import UserNotifications
import WatchProtocol

/// Opens what the Mac sealed (`PushSeal`): the relay and Apple only carry "A chat needs you", and this puts the real
/// title, text and buttons in before the notification shows. If it can't be opened, the plain words stay.
///
/// Also gives a single-choice question's push one button per option before it shows.
///
/// The Mac sends such a push with category `PROMPT_CHOICE`, `mutable-content` and the labels in `option0`…`option3`.
/// Button titles belong to a category registered ahead of time, so this registers one for these labels
/// (`QuickAnswer.choiceCategory`) and points the notification at it. The app answers the tap like Allow / Deny.
final class NotificationService: UNNotificationServiceExtension {
    /// Choice categories kept registered, newest first, so the list doesn't grow forever.
    private static let recentKey = "recentChoiceCategories"
    private static let keep = 24

    private var contentHandler: ((UNNotificationContent) -> Void)?
    private var original: UNNotificationContent?

    override func didReceive(_ request: UNNotificationRequest,
                             withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        self.contentHandler = contentHandler
        original = request.content
        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent else { return finish(request.content) }
        Self.unseal(content)
        original = content
        guard content.categoryIdentifier == PushCategory.choice else { return finish(content) }
        let options = (0..<PendingPrompt.maxQuickOptions).compactMap { content.userInfo["option\($0)"] as? String }
        guard !options.isEmpty else { return finish(content) }

        let id = QuickAnswer.choiceCategory(options: options)
        let actions = options.indices.map {
            UNNotificationAction(identifier: QuickAnswer.option($0).actionId, title: options[$0], options: [.authenticationRequired])
        } + [UNNotificationAction(identifier: "OPEN", title: "Open", options: [.foreground])]
        let category = UNNotificationCategory(identifier: id, actions: Array(actions.prefix(PendingPrompt.maxQuickOptions + 1)),
                                              intentIdentifiers: [])

        let defaults = UserDefaults.standard
        var recent = defaults.stringArray(forKey: Self.recentKey) ?? []
        recent.removeAll { $0 == id }
        recent.insert(id, at: 0)
        recent = Array(recent.prefix(Self.keep))
        defaults.set(recent, forKey: Self.recentKey)

        let center = UNUserNotificationCenter.current()
        center.getNotificationCategories { existing in
            let prefix = PushCategory.choice + "."
            var all = existing.filter {
                $0.identifier != id && (!$0.identifier.hasPrefix(prefix) || recent.contains($0.identifier))
            }
            all.insert(category)
            center.setNotificationCategories(all)
            // Reading them back waits until they're registered, so the notification shows with its buttons.
            center.getNotificationCategories { _ in
                content.categoryIdentifier = id
                self.finish(content)
            }
        }
    }

    private static func unseal(_ content: UNMutableNotificationContent) {
        guard let sealed = content.userInfo[PushSeal.field] as? String, let key = PhonePushKey.load(),
              let data = PushSeal.open(sealed, key: key, .note),
              var info = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let aps = info.removeValue(forKey: "aps") as? [String: Any],
              let alert = aps["alert"] as? [String: String] else { return }
        content.title = alert["title"] ?? content.title
        content.body = alert["body"] ?? content.body
        content.categoryIdentifier = aps["category"] as? String ?? ""
        content.threadIdentifier = aps["thread-id"] as? String ?? ""
        if aps["sound"] == nil { content.sound = nil }   // sound switched off: the relay always asks for one
        content.userInfo = info
    }

    override func serviceExtensionTimeWillExpire() {
        if let original { finish(original) }
    }

    private func finish(_ content: UNNotificationContent) {
        contentHandler?(content)
        contentHandler = nil
    }
}
