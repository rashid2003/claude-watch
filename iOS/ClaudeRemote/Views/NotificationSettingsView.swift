import SwiftUI
import UserNotifications
import WatchProtocol

struct NotificationSettingsRoute: Hashable { let key: String }

/// What one Mac tells this iPhone about, and how. The choices are kept on the Mac, per iPhone.
struct NotificationSettingsView: View {
    @Environment(RemoteStore.self) private var store
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var phase
    let mac: MacLink
    @State private var permission: UNAuthorizationStatus?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                state
                Divider()
                SectionTitle("chats")
                event(.prompt, "a chat needs you", "permission, question or plan · answer from the notification")
                event(.finished, "a chat finished", "with the start of claude's answer")
                event(.failed, "a chat failed or hit its limit", nil)
                if has(.mineOnly) {
                    Divider().padding(.top, 8)
                    SectionTitle("finished and failed chats")
                    option(.mineOnly, "only chats i use from here", "off: every chat on the mac")
                    option(.awayOnly, "not while i'm at the mac", "quiet if its keyboard or mouse was used in the last 2 minutes")
                }
                Divider().padding(.top, 8)
                SectionTitle("accounts and mac")
                event(.account, "limits", "a limit reset, an account is free, or a cap is close")
                event(.system, "mac under pressure", "memory, disk or heat")
                if has(.sound) {
                    Divider().padding(.top, 8)
                    SectionTitle("delivery")
                    option(.sound, "sound", "off: they arrive silently")
                }
                if mac.bridgeStatus != nil, !has(.sound) {
                    note("update session watch on this mac for more choices")
                }
            }
            .tint(Theme.clay)
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .dockClearance()
        .screenBackground()
        .navigationTitle("notifications")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task(id: phase) { if phase == .active { await load() } }   // back from iOS Settings too
    }

    @ViewBuilder
    private var state: some View {
        VStack(alignment: .leading, spacing: 5) {
            if store.hasSeveralMacs { note("from \(mac.name)") }
            switch permission {
            case .denied?:
                StatusLine(ok: false, text: "turned off for this app in ios settings")
                Button("› open ios settings") {
                    if let u = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(u) }
                }
                .buttonStyle(.clayLink)
            case .notDetermined?:
                StatusLine(ok: false, text: "not allowed yet", warn: true)
                Button("› allow notifications") { Task { await Notifications.requestAuthorization(); await load() } }
                    .buttonStyle(.clayLink)
            case nil: EmptyView()
            default: StatusLine(ok: true, text: "allowed on this iphone")
            }
            if mac.bridgeStatus?.pushConfigured == false {
                StatusLine(ok: false, text: "off on the mac · turn on the relay in its settings", warn: true)
            }
            if !mac.canSend { StatusLine(ok: false, text: "mac not connected · connect to change these", warn: true) }
        }
        .padding(.vertical, 10)
    }

    private func load() async {
        permission = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        await mac.refreshStatus()
    }

    private func has(_ o: NotifyOption) -> Bool { mac.bridgeStatus?.notify[o.rawValue] != nil }

    private func event(_ e: NotifyEvent, _ title: String, _ hint: String?) -> some View { row(e.rawValue, true, title, hint) }
    private func option(_ o: NotifyOption, _ title: String, _ hint: String?) -> some View { row(o.rawValue, o.standard, title, hint) }

    private func row(_ key: String, _ standard: Bool, _ title: String, _ hint: String?) -> some View {
        Toggle(isOn: Binding(get: { mac.bridgeStatus?.notify[key] ?? standard },
                             set: { on in Task { await store.setNotify(key, on: on, mac: mac) } })) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("▸").foregroundStyle(Theme.clay).fixedSize()
                    Text(title).font(Theme.monoSmall)
                }
                if let hint { note(hint).padding(.leading, 14) }
            }
        }
        .padding(.vertical, 4)
        .frame(minHeight: 44)
        .disabled(!mac.canSend)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(Theme.monoTiny).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
