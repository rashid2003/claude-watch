import SwiftUI

/// The Mac tab's "connection log": how this iPhone tried to reach each Mac (`ConnectionLog`), newest first, so a
/// "couldn't reach your Mac" can be explained after the fact. Copy or share it as plain text for a bug report.
struct ConnectionLogView: View {
    @State private var entries = ConnectionLog.shared.entries
    @State private var confirmClear = false
    @State private var copied = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                Text("connect attempts per route, what answered, what failed and why, app open / background and pushes · kept on this iphone, last \(ConnectionLog.limit) lines")
                    .font(Theme.monoTiny)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 10)
                Divider()
                if entries.isEmpty {
                    Text("nothing yet")
                        .font(Theme.monoSmall).foregroundStyle(.secondary)
                        .padding(.vertical, 16)
                }
                ForEach(entries) { e in
                    row(e)
                    Divider()
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .dockClearance()
        .screenBackground()
        .navigationTitle("connection log")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    UIPasteboard.general.string = ConnectionLog.shared.export()
                    copied = true
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                }
                .accessibilityLabel("Copy log")
                .disabled(entries.isEmpty)
                ShareLink(item: ConnectionLog.shared.export()) {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel("Share log")
                .disabled(entries.isEmpty)
                Button(role: .destructive) { confirmClear = true } label: {
                    Image(systemName: "trash")
                }
                .accessibilityLabel("Clear log")
                .disabled(entries.isEmpty)
            }
        }
        .confirmationDialog("Clear the connection log?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear", role: .destructive) { ConnectionLog.shared.clear() }
        }
        .sensoryFeedback(.success, trigger: copied) { _, now in now }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
        .onReceive(NotificationCenter.default.publisher(for: ConnectionLog.didChange)) { _ in
            entries = ConnectionLog.shared.entries
        }
    }

    private func row(_ e: ConnectionLog.Entry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(glyph(e.kind)).foregroundStyle(color(e.kind)).fixedSize()
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(e.text).foregroundStyle(.primary)
                    Spacer(minLength: 4)
                    Text(Self.time(e.at)).foregroundStyle(.secondary).fixedSize()
                }
                let sub = [e.mac,
                           e.detail?.isEmpty == false ? e.detail : nil,
                           e.count > 1 ? "×\(e.count) since \(Self.time(e.first ?? e.at))" : nil].compactMap { $0 }
                if !sub.isEmpty {
                    Text(sub.joined(separator: " · "))
                        .font(Theme.monoTiny)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(Theme.monoSmall)
        .padding(.vertical, 8)
        .textSelection(.enabled)
        .accessibilityElement(children: .combine)
    }

    private func glyph(_ k: ConnectionLog.Kind) -> String {
        switch k {
        case .ok: "✓"
        case .fail: "✗"
        case .info: "·"
        }
    }

    private func color(_ k: ConnectionLog.Kind) -> Color {
        switch k {
        case .ok: Theme.green
        case .fail: Theme.red
        case .info: .secondary
        }
    }

    /// "23:13:05" today, "Tue 23:13:05" before.
    private static func time(_ d: Date, now: Date = Date()) -> String {
        let t = d.formatted(.dateTime.hour().minute().second())
        return Calendar.current.isDate(d, inSameDayAs: now) ? t : d.formatted(.dateTime.weekday(.abbreviated)) + " " + t
    }
}

/// The Mac tab's way to the connection log.
struct ConnectionLogRoute: Hashable {}
