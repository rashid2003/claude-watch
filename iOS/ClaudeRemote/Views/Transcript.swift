import SwiftUI
import UIKit
import WatchProtocol

/// One row of the chat's lazy list. A finished reply is one row per markdown block, and a long code block,
/// paragraph or list is cut into slices, so no row is much taller than a screen: one text layer many screens
/// tall is drawn blank (the "black page" in long chats), and a lazy list can only skip work a row at a time.
struct TranscriptRow: Identifiable, Equatable {
    enum Content {
        case message(ChatMessage, typing: Bool)
        case tools([ChatMessage])
        /// A sub-agent's Agent / Task call: its own block, shown even with tool calls hidden. Drawn by the chat
        /// screen (`ChatView.agentRow`), which has the Mac's live details for it.
        case agent(ChatMessage)
        case block(Markdown.Block)
        case code(lang: String?, text: String, first: Bool, last: Bool, full: String)
    }

    /// The message id for its first (or only) row, so scrolling to a message lands on it.
    let id: String
    let content: Content
    /// The whole message the row is part of, for "copy reply" and "select text…".
    let source: String
    /// Space above the row: the list has none, so the slices of one code block join up.
    let gap: CGFloat
    /// Changes when what the row draws changes; rows compare by id and version only (cheap for long replies).
    let version: Int

    static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.version == b.version && a.gap == b.gap }
}

/// Turns the open chat's messages into rows, remembering the result: the chat screen's body runs on every change
/// to anything it reads, and only a change to the messages (`RemoteStore.messagesRevision`) rebuilds the rows.
/// A reply's rows are kept by id and text length, so a streaming reply re-parses only itself.
@MainActor final class TranscriptLayout {
    /// Lines of code, and characters of a paragraph, quote or list, per row.
    static let codeSlice = 40
    static let textSlice = 1200
    static let listSlice = 20
    /// Longer replies show at once instead of typing out (typed out, a reply is one row until it is all shown).
    static let typeOutLimit = 4000

    struct Key: Equatable {
        var revision: Int
        var start: Int
        var hideTools: Bool
        var typing: Set<String>
    }

    private var key: Key?
    private var rows: [TranscriptRow] = []
    private var replies: [String: (length: Int, rows: [TranscriptRow])] = [:]

    func rows(_ messages: ArraySlice<ChatMessage>, key: Key) -> [TranscriptRow] {
        if key == self.key { return rows }
        var out: [TranscriptRow] = []
        out.reserveCapacity(messages.count * 2)
        var run: [ChatMessage] = []
        func flush() {
            if run.count == 1 {
                out.append(Self.messageRow(run[0], typing: false))
            } else if run.count > 1 {
                var h = Hasher()
                for m in run { h.combine(m.toolOK); h.combine(m.text.utf16.count) }
                out.append(TranscriptRow(id: "tools:" + run[0].id, content: .tools(run), source: "", gap: 8,
                                         version: h.finalize()))
            }
            run = []
        }
        for m in messages {
            if SubagentRow.isAgent(m) {
                flush()
                var h = Hasher()
                h.combine(m.toolOK)
                h.combine(m.text.utf16.count)
                out.append(TranscriptRow(id: "agent:" + m.id, content: .agent(m), source: m.text, gap: 8,
                                         version: h.finalize()))
                continue
            }
            if m.kind == .tool, m.toolName != FileView.openTool {   // a file you opened always shows
                if !key.hideTools { run.append(m) }
                continue
            }
            flush()
            let typing = key.typing.contains(m.id) && m.text.utf16.count <= Self.typeOutLimit
            if m.kind == .assistant, !typing {
                out += replyRows(m)
            } else {
                out.append(Self.messageRow(m, typing: typing))
            }
        }
        flush()
        // Forget replies no longer in the list once the memo holds many more than it shows.
        if replies.count > 2 * max(messages.count, 100) {
            let ids = Set(messages.lazy.map(\.id))
            replies = replies.filter { ids.contains($0.key) }
        }
        self.key = key
        rows = out
        return out
    }

    private static func messageRow(_ m: ChatMessage, typing: Bool) -> TranscriptRow {
        var h = Hasher()
        h.combine(m.kind)
        h.combine(m.text.utf16.count)
        h.combine(m.toolOK)
        h.combine(typing)
        return TranscriptRow(id: m.id, content: .message(m, typing: typing), source: m.text, gap: 8, version: h.finalize())
    }

    private func replyRows(_ m: ChatMessage) -> [TranscriptRow] {
        let length = m.text.utf16.count
        if let hit = replies[m.id], hit.length == length { return hit.rows }
        let pieces = Self.pieces(m.text)
        let rows = pieces.enumerated().map { k, piece -> TranscriptRow in
            let id = k == 0 ? m.id : m.id + "#\(k)"
            switch piece {
            case .code(let lang, let text, let first, let last, let full):
                return TranscriptRow(id: id, content: .code(lang: lang, text: text, first: first, last: last, full: full),
                                     source: m.text, gap: first ? 8 : 0, version: text.hashValue ^ (last ? 1 : 0))
            case .block(let b):
                return TranscriptRow(id: id, content: .block(b), source: m.text, gap: 8, version: b.hashValue)
            }
        }
        replies[m.id] = (length, rows)
        return rows
    }

    enum Piece: Hashable {
        case block(Markdown.Block)
        case code(lang: String?, text: String, first: Bool, last: Bool, full: String)
    }

    /// A reply's blocks, long ones cut into slices.
    static func pieces(_ text: String) -> [Piece] {
        var out: [Piece] = []
        for b in Markdown.blocks(text) {
            switch b {
            case .code(let lang, let code):
                let lines = code.split(separator: "\n", omittingEmptySubsequences: false)
                let starts = Array(stride(from: 0, to: max(lines.count, 1), by: codeSlice))
                for (n, s) in starts.enumerated() {
                    let slice = lines.isEmpty ? "" : lines[s..<min(s + codeSlice, lines.count)].joined(separator: "\n")
                    out.append(.code(lang: lang, text: slice, first: n == 0, last: n == starts.count - 1, full: code))
                }
            case .paragraph(let t) where t.utf16.count > textSlice:
                out += slices(t).map { .block(.paragraph($0)) }
            case .quote(let t) where t.utf16.count > textSlice:
                out += slices(t).map { .block(.quote($0)) }
            case .list(let items) where items.count > listSlice:
                out += stride(from: 0, to: items.count, by: listSlice).map {
                    .block(.list(Array(items[$0..<min($0 + listSlice, items.count)])))
                }
            default:
                out.append(.block(b))
            }
        }
        return out
    }

    /// Text cut at line breaks into pieces of about `textSlice` characters; a longer line is cut at a space.
    static func slices(_ text: String) -> [String] {
        var out: [String] = []
        var cur = ""
        func push() { if !cur.isEmpty { out.append(cur) }; cur = "" }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var rest = Substring(line)
            while rest.utf16.count > textSlice {
                push()
                let cut = rest.index(rest.startIndex, offsetBy: textSlice, limitedBy: rest.endIndex) ?? rest.endIndex
                let at = rest[..<cut].lastIndex(of: " ").map { rest.index(after: $0) } ?? cut
                out.append(String(rest[..<at]))
                rest = rest[at...]
            }
            if !cur.isEmpty, cur.utf16.count + rest.utf16.count > textSlice { push() }
            cur += cur.isEmpty ? String(rest) : "\n" + rest
        }
        push()
        return out
    }
}

/// Draws one `TranscriptRow`. Equatable on the row, so SwiftUI skips rows that didn't change when the list updates.
struct TranscriptRowView: View, Equatable {
    let row: TranscriptRow
    var expanded = false
    var setExpanded: (Bool) -> Void = { _ in }
    var typed: () -> Void = {}
    var select: (String) -> Void = { _ in }

    static func == (a: Self, b: Self) -> Bool { a.row == b.row && a.expanded == b.expanded }

    var body: some View {
        Group {
            switch row.content {
            case .message(let m, let typing):
                MessageRow(message: m, typing: typing, typed: typed, select: select)
            case .tools(let ms):
                ToolGroupRow(tools: ms, expanded: Binding(get: { expanded }, set: setExpanded))
            case .agent(let m):
                // Normally drawn by the chat screen with its live details; this is the plain fallback.
                SubagentRow(message: m, run: nil, chatWorking: false) {}
            case .block(let b):
                MarkdownBlockView(block: b)
                    .font(Theme.mono)
                    .padding(.horizontal, 8)
                    .contextMenu { replyMenu(copy: nil) }
            case .code(let lang, let text, let first, let last, let full):
                CodeSlice(lang: lang, code: text, full: full, first: first, last: last)
                    .font(Theme.mono)
                    .padding(.horizontal, 8)
                    .contextMenu { replyMenu(copy: full) }
            }
        }
        .padding(.top, row.gap)
    }

    @ViewBuilder private func replyMenu(copy code: String?) -> some View {
        if let code {
            Button { UIPasteboard.general.string = code } label: { Label("Copy code", systemImage: "chevron.left.forwardslash.chevron.right") }
        }
        Button { UIPasteboard.general.string = row.source } label: { Label("Copy reply", systemImage: "doc.on.doc") }
        Button { select(row.source) } label: { Label("Select text…", systemImage: "selection.pin.in.out") }
    }
}

/// Text to select from, in a sheet: the whole message as written, in a read-only text view, where any part can
/// be selected and copied (the list's rows only copy whole blocks or replies).
struct SelectableText: Identifiable {
    let id = UUID()
    let text: String
}

struct SelectTextSheet: View {
    let text: String
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            SelectableTextView(text: text)
                .screenBackground()
                .navigationTitle("select text")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("done") { dismiss() }.font(Theme.mono)
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button(copied ? "copied" : "copy all") {
                            UIPasteboard.general.string = text
                            Haptics.send()
                            copied = true
                        }
                        .font(Theme.mono)
                    }
                }
        }
        .tint(Theme.clay)
    }
}

/// A read-only `UITextView`: drags select any range, and it lays out only what is on screen, so a reply of any
/// length opens at once.
struct SelectableTextView: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let v = UITextView()
        v.isEditable = false
        v.isSelectable = true
        v.backgroundColor = .clear
        v.font = UIFontMetrics.default.scaledFont(for: .monospacedSystemFont(ofSize: 15, weight: .regular))
        v.adjustsFontForContentSizeCategory = true
        v.textContainerInset = UIEdgeInsets(top: 14, left: 10, bottom: 24, right: 10)
        v.alwaysBounceVertical = true
        v.dataDetectorTypes = []
        v.text = text
        return v
    }

    func updateUIView(_ v: UITextView, context: Context) {
        if v.text != text { v.text = text }
    }
}
