import SwiftUI
import UserNotifications
import WatchProtocol

@main
struct ClaudeRemoteApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(delegate.store)
                .environment(delegate.lock)
                .tint(Theme.clay)
                .appUpdates()   // over-the-air manifest: blocking update cover, fetch schedule (AppUpdates.swift)
                // `sessionwatch://chat/<id>`: the Live Activity's Open for prompts it can't answer itself.
                .onOpenURL { url in
                    if let link = DeepLink(url: url) { delegate.store.deepLink = link }
                }
        }
    }
}

/// Keys a protocol-5 Mac adds to a prompt push's `userInfo` (all strings): the prompt's JSON and the live `epoch` /
/// `seq` of the change that added it.
enum PushLive {
    static let prompt = "livePrompt"
    static let epoch = "liveEpoch"
    static let seq = "liveSeq"
}

/// Owns the store (so push callbacks and notification actions can reach it) and handles push registration.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    /// `-demo` (a launch argument, e.g. in the scheme or `simctl launch … -demo`) shows the preview fixtures
    /// without a Mac: for screenshots and trying the UI.
    /// `-demo-pairing` shows the pairing screen the same way.
    static let isDemo = ProcessInfo.processInfo.arguments.contains("-demo") || isDemoPairing
    static let isDemoPairing = ProcessInfo.processInfo.arguments.contains("-demo-pairing")

    let store = isDemoPairing ? RemoteStore(preview: nil, connection: .offline)
        : isDemo ? demoStore() : RemoteStore()
    let lock = isDemo ? AppLock(previewEnabled: false, locked: demo("demoLock") != nil) : AppLock()

    /// Demo knobs, for screenshots of every state (launch arguments such as `-demoState offline` land in
    /// UserDefaults): `demoState` offline | reconnecting | waiting | empty | busy | asks, `demoToast` ok | error,
    /// `demoOpen` chat:<id> | account:<id>, `demoTab` accounts | mac, `demoLock` 1, `demoMacs` 2, `demoLive` 1 | busy,
    /// `demoReply` <seconds> (a reply arrives that long after launch), `demoLong` <messages> (`demoPage` <n> of them loaded; the open chat's
    /// transcript is that long, with very long replies: for scrolling and speed).
    static func demo(_ key: String) -> String? {
        isDemo ? UserDefaults.standard.string(forKey: key) : nil
    }

    private static func demoStore() -> RemoteStore {
        let store: RemoteStore = switch demo("demoState") {
        case "offline": RemoteStore(preview: Fixtures.snapshot, connection: .offline, messages: Fixtures.messages)
        case "reconnecting": RemoteStore(preview: Fixtures.snapshot, connection: .reconnecting, messages: Fixtures.messages)
        case "waiting": RemoteStore(preview: nil, connection: .connecting, paired: true)
        case "empty": RemoteStore(preview: Fixtures.emptySnapshot)
        case "asks": RemoteStore(preview: Fixtures.asksSnapshot, messages: Fixtures.messages)
        case "busy": RemoteStore(preview: Fixtures.busySnapshot, messages: Fixtures.messages, work: Fixtures.work)
        default: RemoteStore(preview: Fixtures.snapshot, messages: Fixtures.messages, work: Fixtures.work)
        }
        if demo("demoMacs") == "2" {   // a second Mac, for the multi-Mac screens
            store.addPreviewMac(name: "Mac mini", snapshot: Fixtures.busySnapshot)
        }
        switch demo("demoToast") {
        case "ok": store.toast = Toast(message: "allowed · Bash", isError: false)
        case "error": store.toast = Toast(message: "Couldn't reach your Mac: the request timed out.", isError: true)
        default: break
        }
        if demo("demoLive") != nil {   // shows the Live Activity with the fixtures, for screenshots
            store.live.start()
            store.live.update(demo("demoLive") == "busy" ? Fixtures.busySnapshot : Fixtures.snapshot, macName: "MacBook Pro")
        }
        if let n = demo("demoLong").flatMap(Int.init) {
            store.demoLoad(Fixtures.longChat(count: n), page: demo("demoPage").flatMap(Int.init) ?? 200)
        }
        if let mode = demo("demoPerf") { Task { @MainActor in await DevPerf.run(store, mode: mode) } }
        if let after = demo("demoReply").flatMap(Double.init) {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(after))
                store.demoAppend(ChatMessage(id: "demo-reply", kind: .assistant, at: Date(), text: Fixtures.markdownReply))
            }
        }
        if let path = demo("demoFile") {   // `open <path>` in a terminal session while the chat is on screen
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(4))
                store.demoAppend(ChatMessage(id: "demo-file", kind: .tool, at: Date(), text: "Opened " + (path as NSString).lastPathComponent,
                                             toolName: FileView.openTool, toolOK: true, path: path))
            }
        }
        if let open = demo("demoOpen") {
            if open.hasPrefix("chat:") { store.deepLink = .chat(String(open.dropFirst(5))) }
            if open.hasPrefix("account:") { store.deepLink = .account(String(open.dropFirst(8))) }
        }
        return store
    }

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        Theme.applyAppearance()
        UNUserNotificationCenter.current().delegate = self
        Notifications.registerCategories()
        if !Self.isDemo { store.live.registerBackgroundRefresh() }
        return true
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
        if !Self.isDemo { store.live.scheduleRefresh() }
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        ConnectionLog.shared.add("push: registered with Apple")
        store.didReceivePushToken(Notifications.hex(deviceToken))
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // Expected in the Simulator and without a push entitlement; the app works without push.
        ConnectionLog.shared.add("push: registration failed", detail: error.localizedDescription, kind: .fail)
    }

    /// A silent push from the Mac: prompts answered elsewhere (on the Mac, another phone, the Live Activity), so
    /// their notifications come off the Lock Screen.
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        guard let sealed = userInfo[PushSeal.field] as? String, let key = PhonePushKey.load(),
              let data = PushSeal.open(sealed, key: key, .note),
              let list = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["clearPrompts"] as? String else {
            ConnectionLog.shared.add("push: silent, nothing to do")
            return completionHandler(.noData)
        }
        let ids = Set(list.split(separator: ",").map(String.init))   // as the Mac sent them: matched against raw ids
        ConnectionLog.shared.add("push: \(ids.count) prompt\(ids.count == 1 ? "" : "s") answered elsewhere")
        Task {
            await Notifications.clear(promptIds: ids)
            completionHandler(.newData)
        }
    }

    // MARK: UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions {
        if notification.request.content.userInfo["scoped"] as? Bool != true {   // not this app's own failure notes
            ConnectionLog.shared.add("push: \(notification.request.content.title)", detail: "app open")
        }
        let info = notification.request.content.userInfo
        await takePushedPrompt(info)
        if await MainActor.run(body: { store.isShowing(info) }) { return [] }   // the chat on screen says it already
        return [.banner, .list, .sound]
    }

    /// A prompt push from a Mac on protocol 5 carries the prompt itself (`livePrompt`, its JSON) and the `seq` of the
    /// change that added it (`liveSeq`, `liveEpoch`): the chat shows it straight away, before the socket is back up.
    private nonisolated func takePushedPrompt(_ info: [AnyHashable: Any]) async {
        guard let json = info[PushLive.prompt] as? String,
              let p = try? WireCoder.decoder.decode(PendingPrompt.self, from: Data(json.utf8)) else { return }
        let device = info[PushKey.device] as? String
        let epoch = info[PushLive.epoch] as? String
        let seq = (info[PushLive.seq] as? String).flatMap(UInt64.init) ?? (info[PushLive.seq] as? NSNumber)?.uint64Value
        await MainActor.run { store.pushedPrompt(p, device: device, epoch: epoch, seq: seq) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        // Ids as the lists know them: tagged for the Mac that sent the push (`PushKey.device`; none from older Macs,
        // or this app's own failure notes, which carry them tagged already).
        let device = info["scoped"] as? Bool == true ? nil : info[PushKey.device] as? String
        let chatId = (info["chatId"] as? String).map { CommandRunner.scoped($0, device: device) }
        let promptId = (info["promptId"] as? String).map { CommandRunner.scoped($0, device: device) }
        let profileId = (info["profileId"] as? String).map { CommandRunner.scoped($0, device: device) }
        let action = response.actionIdentifier
        ConnectionLog.shared.add(action == UNNotificationDefaultActionIdentifier ? "push: opened"
                                     : "push: \(action.lowercased()) from the notification",
                                 detail: response.notification.request.content.title)

        switch action {
        case Notifications.Action.allow, Notifications.Action.always, Notifications.Action.deny:
            // The same command PromptCard sends; may run with the app launched in the background, no UI.
            guard let chatId, let promptId, let decision = Notifications.decision(for: action) else { return }
            if await Notifications.runInBackground(.answer(chatId: chatId, promptId: promptId, decision: decision),
                                                   chatId: chatId) {
                // Opening the app right after shows it answered, even if the Mac's state still lists it for a moment.
                await MainActor.run { store.answeredElsewhere(promptId: promptId, chatId: chatId) }
            }
        case Notifications.Action.cont:
            guard let chatId else { return }
            _ = await Notifications.runInBackground(.reply(chatId: chatId, text: "continue"), chatId: chatId)
        case _ where action.hasPrefix("OPTION_"):
            // One of a question's options (buttons the notification service added).
            guard let answer = QuickAnswer(actionId: action), let chatId, let promptId else { return }
            if await Notifications.answerInBackground(answer, chatId: chatId, promptId: promptId, info: info) {
                await MainActor.run { store.answeredElsewhere(promptId: promptId, chatId: chatId) }
            }
        default:   // OPEN or a tap on the notification
            await takePushedPrompt(info)
            await MainActor.run {
                if let chatId { store.deepLink = .chat(chatId) } else if let profileId { store.deepLink = .account(profileId) }
            }
        }
    }
}
