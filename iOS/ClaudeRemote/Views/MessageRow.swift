import SwiftUI
import UIKit
import WatchProtocol

/// One transcript line, terminal style: "> you", plain assistant text, "● tool ✓", red errors.
struct MessageRow: View {
    let message: ChatMessage
    /// A reply that just arrived: typed out instead of shown at once. `typed` fires when it is all shown.
    var typing = false
    var typed: () -> Void = {}
    /// Opens the message in the "select text" sheet.
    var select: ((String) -> Void)? = nil
    @Environment(\.openURL) private var openURL

    var body: some View {
        switch message.kind {
        case .user: user
        case .assistant: assistant
        case .tool: tool
        case .error: error
        }
    }

    private var user: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text("> ").foregroundStyle(Theme.clay).fontWeight(.bold).fixedSize()
            Text(Self.markdown(message.text))
                .fontWeight(.medium)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(Theme.mono)
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 4).fill(Theme.highlight))
        .contextMenu { menu(copy: "Copy message") }
        .padding(.top, 6)
    }

    /// Copy, and "select text…" for part of it: rows don't use `.textSelection`, which is slow on long chats
    /// and only copies the whole text anyway.
    @ViewBuilder private func menu(copy title: String) -> some View {
        Button { UIPasteboard.general.string = message.text } label: { Label(title, systemImage: "doc.on.doc") }
        if let select {
            Button { select(message.text) } label: { Label("Select text…", systemImage: "selection.pin.in.out") }
        }
    }

    private var assistant: some View {
        Group {
            if typing {
                TypedReply(text: message.text, done: typed)
            } else {
                MarkdownView(text: message.text)
            }
        }
        .font(Theme.mono)
        .padding(.horizontal, 8)
        .contextMenu { menu(copy: "Copy reply") }
    }

    /// A file tool's row opens its file.
    @ViewBuilder private var tool: some View {
        if let path = message.path {
            Button { openURL(FileRef(path: path).url) } label: { toolLine.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .accessibilityHint("Opens the file")
        } else {
            toolLine
        }
    }

    private var toolLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("●").foregroundStyle(dotColor).fixedSize()
            Text(message.text)
                .foregroundStyle(.secondary)
                .underline(message.path != nil, color: Theme.clay.opacity(0.6))
                .lineLimit(2)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            // A text glyph (not a ProgressView) so the running state sits on the same baseline as ✓ / ✗.
            Group {
                switch message.toolOK {
                case .some(true): Text("✓").foregroundStyle(Theme.green)
                case .some(false): Text("✗").foregroundStyle(Theme.red)
                case .none: BusyGlyph(color: Theme.yellow)
                }
            }
            .fixedSize()
            .frame(minWidth: 14)
            .contentTransition(.opacity)
        }
        .animation(.snappy, value: message.toolOK)
        .font(Theme.monoSmall)
        .padding(.horizontal, 8)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(message.text), \(message.toolOK.map { $0 ? "succeeded" : "failed" } ?? "running")")
    }

    private var dotColor: Color {
        switch message.toolOK {
        case .some(true): Theme.green
        case .some(false): Theme.red
        case .none: Theme.yellow
        }
    }

    private var error: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("✗").fixedSize()
            Text(message.text)
            Spacer(minLength: 0)
        }
        .font(Theme.monoSmall)
        .foregroundStyle(Theme.red)
        .padding(.horizontal, 8)
        .contextMenu { menu(copy: "Copy error") }
    }

    /// Inline markdown (bold, code, links) with line breaks kept; plain text if it doesn't parse.
    @MainActor static func markdown(_ text: String) -> AttributedString { Markdown.inline(text) }
}

/// A reply typed out over a second or so, with a block cursor, then shown in full. Long replies type
/// faster, so none takes longer than about 1.8 s; the text may still grow while it types.
struct TypedReply: View {
    let text: String
    let done: () -> Void
    @State private var shown = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let finished = shown >= text.count
        Group {
            if finished {
                MarkdownView(text: text)
            } else {
                MarkdownView(text: String(text.prefix(shown)) + "\u{00A0}▍", cache: false)
            }
        }
        .task(id: text) {
            if reduceMotion { shown = text.count; done(); return }
            let step = max(3, text.count / 54)   // ~54 frames of 33 ms
            while shown < text.count {
                try? await Task.sleep(for: .milliseconds(33))
                if Task.isCancelled { return }
                shown = min(text.count, shown + step)
            }
            done()
        }
    }
}

/// A run of tool calls as one row: "▸ 7 tools · Edited App.swift ✓". Tap to show or hide each call.
struct ToolGroupRow: View {
    let tools: [ChatMessage]
    @Binding var expanded: Bool

    private var running: ChatMessage? { tools.last { $0.toolOK == nil } }
    private var failed: Int { tools.filter { $0.toolOK == false }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.snappy) { expanded.toggle() }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(expanded ? "▾" : "▸").foregroundStyle(.secondary).fixedSize()
                    Text("\(tools.count) tools").fontWeight(.semibold).fixedSize()
                    if !expanded {
                        Text("· " + (running ?? tools[tools.count - 1]).text)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 4)
                    Group {
                        if running != nil {
                            BusyGlyph(color: Theme.yellow)
                        } else if failed > 0 {
                            Text("✗ \(failed)").foregroundStyle(Theme.red)
                        } else {
                            Text("✓").foregroundStyle(Theme.green)
                        }
                    }
                    .fixedSize()
                    .frame(minWidth: 14)
                }
                .font(Theme.monoSmall)
                .padding(.horizontal, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(tools.count) tool calls\(failed > 0 ? ", \(failed) failed" : "")\(running != nil ? ", running" : "")")
            .accessibilityHint(expanded ? "Hides the tool calls" : "Shows the tool calls")
            if expanded {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(tools) { MessageRow(message: $0) }
                }
                .padding(.leading, 14)
                .overlay(alignment: .leading) { Rectangle().fill(Color.secondary.opacity(0.3)).frame(width: 2).padding(.leading, 10) }
                .transition(.opacity)
            }
        }
    }
}

/// A reply waiting on the Mac for Claude to finish its turn, or one that couldn't be sent.
struct QueuedReplyRow: View {
    let reply: QueuedReply
    let removing: Bool
    let remove: () -> Void
    var sendNow: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text("> ").foregroundStyle(Theme.clay).fontWeight(.bold).fixedSize()
                Text(reply.text)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if removing {
                    ProgressView().controlSize(.small)
                } else {
                    Button(action: remove) {
                        Text("✕").foregroundStyle(.secondary).frame(minWidth: 28, minHeight: 28)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove queued message")
                }
            }
            .font(Theme.mono)
            HStack(spacing: 8) {
                Text(reply.error.map { "not sent · " + $0 } ?? "queued · sends when Claude finishes")
                    .font(Theme.monoTiny)
                    .foregroundStyle(reply.error == nil ? Color.secondary : Theme.red)
                Spacer(minLength: 0)
                if let sendNow, !removing {
                    Button(action: sendNow) {
                        Text(reply.error == nil ? "send now ⏎" : "retry ⏎").font(Theme.monoTiny).foregroundStyle(Theme.clay)
                            .frame(minHeight: 28)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(reply.error == nil ? "Interrupt Claude and send now" : "Retry sending")
                }
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.secondary.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        .padding(.top, 6)
    }
}

/// sending → sent → delivered, for this phone's own answers and replies: ◌ not written yet, ◷ waiting for the Mac
/// (offline), ✓ on its way, ✓✓ the Mac has it, ! didn't go through.
struct DeliveryGlyph: View {
    let state: OutboxEntry.State

    var body: some View {
        Text(glyph)
            .font(Theme.monoTiny)
            .foregroundStyle(color)
            .fixedSize()
            .contentTransition(.opacity)
            .animation(.snappy, value: state)
            .accessibilityLabel(label)
    }

    private var glyph: String {
        switch state {
        case .local: "◌"
        case .queuedOffline: "◷"
        case .sent: "✓"
        case .accepted, .done: "✓✓"
        case .failed: "!"
        }
    }

    private var color: Color {
        switch state {
        case .accepted, .done: Theme.green
        case .failed: Theme.red
        default: .secondary
        }
    }

    private var label: String {
        switch state {
        case .local: "sending"
        case .queuedOffline: "waiting for the Mac"
        case .sent: "sent"
        case .accepted, .done: "delivered"
        case .failed: "not sent"
        }
    }
}

/// A reply this phone sent, drawn at once (before the Mac has it) until the transcript line replaces it. Waiting
/// offline or failed, it offers retry (same command), edit and remove.
struct LocalReplyRow: View {
    let entry: OutboxEntry
    let text: String
    var retry: () -> Void = {}
    var edit: () -> Void = {}
    var remove: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text("> ").foregroundStyle(Theme.clay).fontWeight(.bold).fixedSize()
                Text(MessageRow.markdown(text))
                    .fontWeight(.medium)
                    .foregroundStyle(entry.state == .failed ? Color.secondary : Color.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                DeliveryGlyph(state: entry.state).padding(.leading, 6)
            }
            .font(Theme.mono)
            if entry.state == .failed || entry.state == .queuedOffline {
                HStack(spacing: 12) {
                    Text(entry.state == .failed ? "not sent · " + (entry.reason ?? "the Mac didn't take it")
                                                : "waiting for the Mac · sends when it's back")
                        .font(Theme.monoTiny)
                        .foregroundStyle(entry.state == .failed ? Theme.red : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if entry.state == .failed {
                        Button("retry", action: retry).accessibilityLabel("Retry sending")
                    }
                    Button("edit", action: edit).accessibilityLabel("Edit the message")
                    Button(action: remove) { Text("✕").frame(minWidth: 24) }.accessibilityLabel("Remove the message")
                }
                .font(Theme.monoTiny)
                .buttonStyle(LinkButtonStyle(color: Theme.clay, font: Theme.monoTiny))
                .frame(minHeight: 28)
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 4).fill(Theme.highlight.opacity(entry.state == .local ? 0.6 : 1)))
        .overlay {
            if entry.state == .failed { RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.red.opacity(0.6), lineWidth: 1) }
        }
        .padding(.top, 6)
        .accessibilityElement(children: .contain)
    }
}

#Preview {
    ScrollView {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Fixtures.messages) { MessageRow(message: $0) }
        }
        .padding()
    }
    .screenBackground()
}

/// The live "✻ writing···" line at the end of a chat while Claude works on its reply.
struct WritingIndicator: View {
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            BusyGlyph(color: Theme.clay)
            TimelineView(.periodic(from: .now, by: 0.4)) { ctx in
                let dots = Int(ctx.date.timeIntervalSinceReferenceDate / 0.4) % 4
                Text(text + String(repeating: "·", count: dots))
                    .foregroundStyle(Theme.clay.opacity(0.85))
                    .contentTransition(.identity)
            }
            Spacer(minLength: 0)
        }
        .font(Theme.monoSmall)
        .padding(.horizontal, 8)
        .padding(.top, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Claude is \(text)")
    }
}
