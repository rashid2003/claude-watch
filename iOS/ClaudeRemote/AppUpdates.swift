import SwiftUI
import UIKit
import WatchProtocol

/// The over-the-air manifest on the iPhone (`AppManifest`, served by the relay): fetched at launch, every 6 hours
/// while open and on coming to the foreground (at most hourly). Below the minimum version a full-screen
/// "Update required" cover blocks the app (App Store / TestFlight link); a newer version shows a banner on the
/// chats tab; announcements are cards there, opened as an in-app page. Content only, never code (guideline 2.5.2).
@MainActor
enum AppUpdates {
    static let center: UpdateCenter = {
        if AppDelegate.isDemo, let demo = UserDefaults.standard.string(forKey: "demoUpdate") {
            return UpdateCenter(preview: Self.demoManifest(demo), platform: .ios, currentVersion: "1.0")
        }
        let info = Bundle.main.infoDictionary
        let raw = UserDefaults.standard.string(forKey: "manifestURL") ?? AppManifest.defaultURL   // `-manifestURL …` overrides
        let loader = AppDelegate.isDemo ? nil : URL(string: raw).flatMap { url -> ManifestLoader? in
            guard url.scheme?.lowercased() == "https", url.host != nil else { return nil }
            let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            return ManifestLoader(url: url, cacheFile: dir.appendingPathComponent("manifest-cache.json"))
        }
        return UpdateCenter(platform: .ios,
                            currentVersion: info?["CFBundleShortVersionString"] as? String,
                            currentBuild: info?["CFBundleVersion"] as? String,
                            loader: loader, seen: .defaults("announcements.seen"))
    }()

    /// `-demo -demoUpdate blocked | soft | news`, for screenshots.
    static func demoManifest(_ kind: String) -> AppManifest {
        let news = Announcement(
            id: "demo-news", title: "Answer from the Lock Screen",
            summary: "Allow, deny or pick an option without opening the app.",
            body: """
            # Answer from the Lock Screen
            Prompts now come with **Allow**, **Deny** and the question's options right on the notification.

            ## How it works
            - Long-press a Session Watch notification
            - Pick an answer; the Mac gets it at once
            > Works over the relay too, end-to-end encrypted.
            """, priority: 1)
        let release = PlatformRelease(minimumVersion: kind == "blocked" ? "1.1" : "1.0", latestVersion: "1.2",
                                      downloadURL: "https://testflight.apple.com/",
                                      releaseNotes: "Lock Screen answers and a faster chat list.")
        return AppManifest(platforms: ["ios": release], announcements: kind == "soft" ? [] : [news])
    }
}

// MARK: - Forced update

/// On the app's root: the blocking cover, plus the fetch schedule.
struct AppUpdatesModifier: ViewModifier {
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        let c = AppUpdates.center
        content
            .fullScreenCover(isPresented: Binding(get: { c.blocked != nil }, set: { _ in })) {
                if let info = c.blocked {
                    UpdateRequiredView(info: info).interactiveDismissDisabled()
                }
            }
            .task { c.start() }
            .onChange(of: phase) { _, p in
                if p == .active { c.refreshIfStale() }
            }
    }
}

extension View {
    func appUpdates() -> some View { modifier(AppUpdatesModifier()) }
}

struct UpdateRequiredView: View {
    let info: UpdateInfo
    @Environment(\.openURL) private var openURL
    @State private var checking = false

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            Text("✻")
                .font(.system(size: 52, weight: .regular, design: .monospaced))
                .foregroundStyle(Theme.clay)
                .accessibilityHidden(true)
            Text("update required").font(Theme.monoTitle)
            Text(explanation)
                .font(Theme.mono).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let notes = info.releaseNotes, !notes.isEmpty {
                Text(notes).font(Theme.monoSmall).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if let url = info.url {
                Button { openURL(url) } label: {
                    Text(storeLabel(url)).frame(maxWidth: .infinity)
                }
                .buttonStyle(.clay)
            }
            Button(checking ? "checking…" : "check again") {
                checking = true
                Task { await AppUpdates.center.refresh(); checking = false }
            }
            .buttonStyle(.clayLink)
            .disabled(checking)
        }
        .padding(28)
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background.ignoresSafeArea())
    }

    private var explanation: String {
        if let m = info.message, !m.isEmpty { return m }
        let have = info.currentVersion.map { " (\($0))" } ?? ""
        let need = info.minimumVersion.map { "version \($0) or later" } ?? "a newer version"
        return "This version of Session Watch\(have) is no longer supported. Install \(need) to keep using it."
    }

    private func storeLabel(_ url: URL) -> String {
        let s = url.absoluteString.lowercased()
        if s.hasPrefix("itms-beta") || s.contains("testflight") { return "update in TestFlight" }
        if s.hasPrefix("itms-apps") || s.contains("apps.apple.com") { return "update in the App Store" }
        return "get the update"
    }
}

// MARK: - Soft update and announcements

/// Top of the chats tab: the update banner, then announcement cards.
struct UpdateNotices: View {
    @State private var open: Announcement?

    var body: some View {
        let c = AppUpdates.center
        if c.softUpdate != nil || !c.announcements.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                if let u = c.softUpdate { UpdateBanner(info: u) }
                ForEach(c.announcements) { a in
                    AnnouncementCard(a: a, onOpen: { open = a }, onDismiss: { withAnimation(.snappy) { c.markSeen(a.id) } })
                }
            }
            .padding(.vertical, 8)
            .sheet(item: $open) { a in AnnouncementPage(a: a) }
        }
    }
}

struct UpdateBanner: View {
    let info: UpdateInfo
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("↑").foregroundStyle(Theme.clay).fixedSize()
            VStack(alignment: .leading, spacing: 2) {
                Text("Session Watch \(info.latestVersion ?? "") is out").foregroundStyle(.primary)
                if let notes = info.releaseNotes, !notes.isEmpty {
                    Text(notes).font(Theme.monoTiny).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 4)
            if let url = info.url {
                Button("update") { openURL(url) }.buttonStyle(.clayLink).fixedSize()
            }
            Button {
                withAnimation(.snappy) { AppUpdates.center.markSeen(info.seenId) }
            } label: {
                Image(systemName: "xmark").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
        }
        .font(Theme.monoSmall)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 5).fill(Theme.clay.opacity(0.10)))
    }
}

struct AnnouncementCard: View {
    let a: Announcement
    let onOpen: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Button(action: onOpen) {
                HStack(alignment: .top, spacing: 8) {
                    Text("✻").foregroundStyle(Theme.clay).fixedSize()
                    VStack(alignment: .leading, spacing: 3) {
                        Text(a.title).font(Theme.monoBold).foregroundStyle(.primary)
                        if let s = a.summary, !s.isEmpty {
                            Text(s).font(Theme.monoTiny).foregroundStyle(.secondary).lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                    }
                    Spacer(minLength: 0)
                    if !a.content.isEmpty {
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(a.content.isEmpty)
            .accessibilityHint(a.content.isEmpty ? "" : "Opens the announcement")
            Button(action: onDismiss) {
                Image(systemName: "xmark").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
        }
        .font(Theme.monoSmall)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.code))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.hairline, lineWidth: 0.5))
    }
}

/// An announcement rendered in the app (SwiftUI, no Safari).
struct AnnouncementPage: View {
    let a: Announcement
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(a.title).font(.system(.title2, design: .monospaced, weight: .semibold))
                    // Without blocks or a body the summary *is* the content; don't print it twice.
                    if let s = a.summary, !s.isEmpty, a.hasOwnContent {
                        Text(s).font(Theme.mono).foregroundStyle(.secondary)
                    }
                    AnnouncementContentView(blocks: a.content)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Theme.background.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("close") { dismiss() }.font(Theme.mono)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("got it") {
                        AppUpdates.center.markSeen(a.id)
                        dismiss()
                    }
                    .font(Theme.monoBold)
                    .accessibilityHint("Closes and hides this card")
                }
            }
        }
        .tint(Theme.clay)
    }
}
