import AppKit
import SwiftUI
import WatchCore

/// The over-the-air manifest on the Mac (`AppManifest`, served by the relay): fetched at launch and every 6 hours.
/// Below the minimum version every window shows only "Update required" (download + Quit); a newer version shows a
/// banner in Overview and a line in the menu bar popover; announcements are cards in Overview, opened in-app.
@MainActor
enum AppUpdates {
    static let center: UpdateCenter = {
        let raw = WatchModel.shared.config.manifestURL.trimmingCharacters(in: .whitespaces)
        let loader = URL(string: raw).flatMap { url -> ManifestLoader? in
            guard ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { return nil }
            return ManifestLoader(url: url, cacheFile: Paths.manifestCache)
        }
        let info = Bundle.main.infoDictionary
        return UpdateCenter(platform: .mac,
                            currentVersion: info?["CFBundleShortVersionString"] as? String,   // nil under `swift run`: never blocks
                            currentBuild: info?["CFBundleVersion"] as? String,
                            loader: loader, seen: .file(Paths.announcementsSeen))
    }()

    static let interval: Duration = .seconds(6 * 3600)
    private static var loop: Task<Void, Never>?

    static func start() {
        guard loop == nil else { return }
        loop = Task { @MainActor in
            while !Task.isCancelled {
                await center.refresh()
                if center.blocked != nil { WatchModel.shared.showMain() }
                try? await Task.sleep(for: interval)
            }
        }
    }
}

// MARK: - Forced update

/// Swaps a window's content for the "Update required" screen while the running version is below the minimum.
struct UpdateGate: ViewModifier {
    var compact = false

    @ViewBuilder
    func body(content: Content) -> some View {
        if let info = AppUpdates.center.blocked {
            UpdateRequiredView(info: info, compact: compact)
        } else {
            content
        }
    }
}

extension View {
    func updateGate(compact: Bool = false) -> some View { modifier(UpdateGate(compact: compact)) }
}

struct UpdateRequiredView: View {
    let info: UpdateInfo
    var compact = false
    @State private var checking = false

    var body: some View {
        VStack(spacing: compact ? 10 : 14) {
            Text("✻").font(.system(size: compact ? 28 : 44, design: .monospaced)).foregroundStyle(Theme.clay)
                .accessibilityHidden(true)
            Text("Update required").font(.system(compact ? .headline : .title2, design: .monospaced).weight(.semibold))
            Text(explanation)
                .font(Theme.mono).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let notes = info.releaseNotes, !notes.isEmpty, !compact {
                Text(notes).font(Theme.monoSmall).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                if let url = info.url {
                    Button("Download update") { NSWorkspace.shared.open(url) }
                        .keyboardShortcut(.defaultAction)
                }
                Button(checking ? "Checking…" : "Check again") {
                    checking = true
                    Task { await AppUpdates.center.refresh(); checking = false }
                }
                .disabled(checking)
                Button("Quit") { WatchModel.shared.quit() }
            }
            .padding(.top, 4)
        }
        .padding(compact ? 16 : 40)
        .frame(maxWidth: compact ? 440 : 520)
        .frame(maxWidth: .infinity, maxHeight: compact ? nil : .infinity)
    }

    private var explanation: String {
        if let m = info.message, !m.isEmpty { return m }
        let have = info.currentVersion.map { " \($0)" } ?? ""
        let need = info.minimumVersion.map { "Version \($0) or later" } ?? "A newer version"
        return "This version of Session Watch\(have) is no longer supported. \(need) is needed to keep working."
    }
}

// MARK: - Soft update and announcements

/// Top of Overview: the update banner, then announcement cards.
struct UpdateNotices: View {
    @State private var open: Announcement?

    var body: some View {
        let c = AppUpdates.center
        if c.softUpdate != nil || !c.announcements.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                if let u = c.softUpdate { UpdateBanner(info: u) }
                ForEach(c.announcements) { a in
                    AnnouncementCard(a: a, onOpen: { open = a }, onDismiss: { c.markSeen(a.id) })
                }
            }
            .sheet(item: $open) { a in AnnouncementPage(a: a) }
        }
    }
}

struct UpdateBanner: View {
    let info: UpdateInfo

    var body: some View {
        Panel {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(Theme.clay).font(.title3)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Session Watch \(info.latestVersion ?? "") is available").fontWeight(.semibold)
                    if let have = info.currentVersion {
                        Text("You have \(have).").foregroundStyle(.secondary)
                    }
                    if let notes = info.releaseNotes, !notes.isEmpty {
                        Text(notes).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .font(Theme.mono)
                Spacer()
                if let url = info.url {
                    Button("Download") { NSWorkspace.shared.open(url) }
                }
                Button { AppUpdates.center.markSeen(info.seenId) } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .help("Hide until the next version")
            }
        }
    }
}

struct AnnouncementCard: View {
    let a: Announcement
    let onOpen: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        Panel {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "megaphone").foregroundStyle(Theme.clay)
                VStack(alignment: .leading, spacing: 3) {
                    Text(a.title).fontWeight(.semibold)
                    if let s = a.summary, !s.isEmpty {
                        Text(s).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                .font(Theme.mono)
                Spacer()
                if !a.content.isEmpty {
                    Button("Read", action: onOpen)
                }
                Button(action: onDismiss) { Image(systemName: "xmark") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .help("Dismiss")
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if !a.content.isEmpty { onOpen() } }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Dismiss", onDismiss)
    }
}

/// An announcement rendered in-app (no browser).
struct AnnouncementPage: View {
    let a: Announcement
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(a.title).font(.system(.title, design: .default).weight(.bold))
                    // Without blocks or a body the summary *is* the content; don't print it twice.
                    if let s = a.summary, !s.isEmpty, a.hasOwnContent {
                        Text(s).foregroundStyle(.secondary)
                    }
                    AnnouncementContentView(blocks: a.content)
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Got it") {
                    AppUpdates.center.markSeen(a.id)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .help("Close and don't show this card again")
            }
            .padding(12)
        }
        .frame(minWidth: 520, idealWidth: 600, minHeight: 420, idealHeight: 560)
        .tint(Theme.clay)
    }
}

/// A line in the menu bar popover when an update is out.
struct UpdateMenuItem: View {
    var body: some View {
        if let u = AppUpdates.center.softUpdate {
            Divider().padding(.top, 2)
            HStack {
                Image(systemName: "arrow.down.circle").foregroundStyle(Theme.clay)
                Text("Session Watch \(u.latestVersion ?? "") is available")
                Spacer()
                if let url = u.url {
                    Button("Download") { NSWorkspace.shared.open(url) }.buttonStyle(.link)
                }
            }
            .font(Theme.monoSmall)
            .padding(.vertical, 4)
        }
    }
}
