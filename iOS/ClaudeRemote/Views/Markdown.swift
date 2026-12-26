import SwiftUI
import WatchProtocol
import UIKit

/// Claude's replies as blocks: headings, paragraphs, lists, quotes, tables and code. Code (or a prompt
/// Claude wrote for you) sits in its own box with a copy button.
enum Markdown {
    enum Block: Hashable {
        case heading(level: Int, text: String)
        case paragraph(String)
        case code(lang: String?, text: String)
        case quote(String)
        case list([Item])
        case table(header: [String], rows: [[String]])
        case rule
    }

    struct Item: Hashable {
        var marker: String   // "•", "3.", "☐", "☑"
        var text: String
        var depth: Int
    }

    /// Splits markdown into blocks, line by line. An unclosed fence (a reply still being typed) runs to the end.
    static func blocks(_ source: String) -> [Block] {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var out: [Block] = []
        var para: [String] = []
        var i = 0
        func flushPara() {
            let text = para.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { out.append(.paragraph(text)) }
            para = []
        }
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if let fence = fenceOpener(trimmed) {
                flushPara()
                let lang = String(trimmed.dropFirst(fence.count)).trimmingCharacters(in: .whitespaces)
                var body: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                    body.append(lines[i]); i += 1
                }
                i += 1   // the closing fence
                out.append(.code(lang: lang.isEmpty ? nil : lang, text: body.joined(separator: "\n")))
                continue
            }
            if trimmed.isEmpty { flushPara(); i += 1; continue }
            if let h = heading(trimmed) { flushPara(); out.append(.heading(level: h.0, text: h.1)); i += 1; continue }
            if isRule(trimmed) { flushPara(); out.append(.rule); i += 1; continue }
            if trimmed.hasPrefix(">") {
                flushPara()
                var q: [String] = []
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    var l = lines[i].trimmingCharacters(in: .whitespaces).dropFirst()
                    if l.first == " " { l = l.dropFirst() }
                    q.append(String(l)); i += 1
                }
                out.append(.quote(q.joined(separator: "\n")))
                continue
            }
            if trimmed.hasPrefix("|"), i + 1 < lines.count, isTableSeparator(lines[i + 1]) {
                flushPara()
                let header = cells(trimmed)
                var rows: [[String]] = []
                i += 2
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    rows.append(cells(lines[i].trimmingCharacters(in: .whitespaces))); i += 1
                }
                out.append(.table(header: header, rows: rows))
                continue
            }
            if listItem(line) != nil {
                flushPara()
                var items: [Item] = []
                while i < lines.count {
                    if let item = listItem(lines[i]) {
                        items.append(item); i += 1
                    } else if !items.isEmpty, !lines[i].trimmingCharacters(in: .whitespaces).isEmpty,
                              lines[i].hasPrefix("  ") || lines[i].hasPrefix("\t") {
                        items[items.count - 1].text += "\n" + lines[i].trimmingCharacters(in: .whitespaces); i += 1
                    } else {
                        break
                    }
                }
                out.append(.list(items))
                continue
            }
            para.append(line)
            i += 1
        }
        flushPara()
        return out
    }

    private static func fenceOpener(_ trimmed: String) -> String? {
        for f in ["```", "~~~"] where trimmed.hasPrefix(f) {
            return String(trimmed.prefix { $0 == f.first })
        }
        return nil
    }

    private static func heading(_ trimmed: String) -> (Int, String)? {
        let hashes = trimmed.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), trimmed.dropFirst(hashes).first == " " else { return nil }
        return (hashes, trimmed.dropFirst(hashes + 1).trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "#")).trimmingCharacters(in: .whitespaces))
    }

    private static func isRule(_ trimmed: String) -> Bool {
        let s = trimmed.replacingOccurrences(of: " ", with: "")
        guard s.count >= 3, let c = s.first, "-*_".contains(c) else { return false }
        return s.allSatisfy { $0 == c }
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        return t.hasPrefix("|") && t.contains("-") && t.allSatisfy { "|-: ".contains($0) }
    }

    private static func cells(_ row: String) -> [String] {
        var r = Substring(row)
        if r.hasPrefix("|") { r = r.dropFirst() }
        if r.hasSuffix("|") { r = r.dropLast() }
        return r.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func listItem(_ line: String) -> Item? {
        let indent = line.prefix { $0 == " " || $0 == "\t" }
        let depth = min(indent.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } / 2, 4)
        let rest = line.dropFirst(indent.count)
        var marker: String
        var body: Substring
        if let c = rest.first, "-*+".contains(c), rest.dropFirst().first == " " {
            marker = "•"; body = rest.dropFirst(2)
        } else {
            let digits = rest.prefix { $0.isNumber }
            guard !digits.isEmpty, digits.count < 4 else { return nil }
            let after = rest.dropFirst(digits.count)
            guard let p = after.first, p == "." || p == ")", after.dropFirst().first == " " else { return nil }
            marker = digits + "."; body = after.dropFirst(2)
        }
        if body.hasPrefix("[ ] ") { marker = "☐"; body = body.dropFirst(4) }
        else if body.hasPrefix("[x] ") || body.hasPrefix("[X] ") { marker = "☑"; body = body.dropFirst(4) }
        return Item(marker: marker, text: String(body), depth: depth)
    }

    @MainActor private static var inlineCache = TwoGenerationCache<String, AttributedString>(limit: 600)

    /// Inline markdown (bold, italics, links, `code`) with line breaks kept; inline code in clay.
    /// `cache: false` for text that changes every frame (a reply being typed out).
    @MainActor static func inline(_ text: String, cache: Bool = true) -> AttributedString {
        if cache, let hit = inlineCache[text] { return hit }
        var parsed = (try? AttributedString(markdown: text,
                                            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
        for run in parsed.runs where run.inlinePresentationIntent?.contains(.code) == true {
            parsed[run.range].foregroundColor = Theme.clay
            parsed[run.range].backgroundColor = Theme.code
        }
        linkFiles(&parsed)
        if cache { inlineCache[text] = parsed }
        return parsed
    }

    /// File paths become links the viewer opens (`View.opensFiles`): markdown links to files, and paths in the text.
    private static func linkFiles(_ s: inout AttributedString) {
        for run in s.runs {
            if let link = run.link {
                if let ref = FileRef(link: link) { s[run.range].link = ref.url }
                continue
            }
            let isCode = run.inlinePresentationIntent?.contains(.code) == true
            mark(&s, run.range, FileLinks.find(in: String(s.characters[run.range]), isCode ? .codeSpan : .prose))
        }
    }

    /// Links `found`, whose ranges are in the text of `part`.
    static func mark(_ s: inout AttributedString, _ part: Range<AttributedString.Index>, _ found: [FileLinks.Match]) {
        guard !found.isEmpty else { return }
        let text = String(s.characters[part])
        for m in found {
            let from = s.characters.index(part.lowerBound, offsetBy: text.distance(from: text.startIndex, to: m.range.lowerBound))
            let to = s.characters.index(from, offsetBy: text.distance(from: m.range.lowerBound, to: m.range.upperBound))
            s[from..<to].link = m.ref.url
            s[from..<to].foregroundColor = Theme.clay
            s[from..<to].underlineStyle = .single
        }
    }
}

/// A cache that never empties all at once: when the newer half fills up, the older half is dropped and the newer
/// becomes the older. What is still on screen is read again soon and moves back to the newer half.
struct TwoGenerationCache<Key: Hashable, Value> {
    let limit: Int
    private var newer: [Key: Value] = [:]
    private var older: [Key: Value] = [:]

    init(limit: Int) { self.limit = limit }

    subscript(key: Key) -> Value? {
        mutating get {
            if let v = newer[key] { return v }
            guard let v = older[key] else { return nil }
            self[key] = v
            return v
        }
        set {
            guard let newValue else { newer[key] = nil; older[key] = nil; return }
            if newer.count >= limit / 2 { older = newer; newer = [:] }
            newer[key] = newValue
        }
    }
}

/// A rendered reply, all its blocks in one view: for a reply being typed out (`cache: false`). In the chat list a
/// finished reply is one row per block instead (`TranscriptLayout`).
struct MarkdownView: View {
    let text: String
    var cache = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(Markdown.blocks(text).enumerated()), id: \.offset) { _, block in
                MarkdownBlockView(block: block, cache: cache)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One block of a reply. Plain `Text` without `.textSelection`: selecting is done in a sheet ("select text…"
/// in the row's menu), which keeps rows cheap and allows selecting part of a reply.
struct MarkdownBlockView: View {
    let block: Markdown.Block
    var cache = true

    var body: some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func inline(_ s: String) -> AttributedString { Markdown.inline(s, cache: cache) }

    @ViewBuilder private var content: some View {
        switch block {
        case .heading(let level, let t):
            Text(inline(t))
                .font(level <= 2 ? Theme.monoTitle : Theme.monoBold)
                .foregroundStyle(level == 1 ? Theme.clay : .primary)
                .padding(.top, level <= 2 ? 4 : 2)
        case .paragraph(let t):
            Text(inline(t))
        case .code(let lang, let t):
            CodeBlock(lang: lang, code: t)
        case .quote(let t):
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 1).fill(Theme.clay.opacity(0.7)).frame(width: 3)
                Text(inline(t)).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .list(let items):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(item.marker)
                            .foregroundStyle(item.marker == "☑" ? Theme.green : Theme.clay)
                            .fixedSize()
                        Text(inline(item.text))
                    }
                    .padding(.leading, CGFloat(item.depth) * 14)
                }
            }
        case .table(let header, let rows):
            MarkdownTable(header: header, rows: rows, inline: inline)
        case .rule:
            Rectangle().fill(Theme.hairline).frame(height: 1).padding(.vertical, 2)
        }
    }
}

/// A fenced code block: its language, a copy button, and the code scrolling sideways so lines never wrap.
struct CodeBlock: View {
    let lang: String?
    let code: String

    var body: some View { CodeSlice(lang: lang, code: code, full: code, first: true, last: true) }
}

/// A few lines of a code block. A long block is cut into slices, each its own row in the chat list: one text
/// thousands of lines tall is too big to draw and shows as a blank box. The first slice carries the header (and
/// copies the whole block), the slices join up into one box.
struct CodeSlice: View {
    let lang: String?
    let code: String
    let full: String
    let first: Bool
    let last: Bool
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if first {
                header
                Rectangle().fill(Theme.hairline).frame(height: 1)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                Text(CodeHighlight.attributed(code, lang: lang))
                    .font(Theme.monoSmall)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 10)
                    .padding(.top, first ? 10 : 0)
                    .padding(.bottom, last ? 10 : 0)
            }
        }
        .background(shape.fill(Theme.code))
        .overlay(shape.stroke(Theme.hairline))
        .clipShape(shape)
    }

    /// Rounded only at the ends of the whole block, so the slices read as one box.
    private var shape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: first ? 6 : 0, bottomLeadingRadius: last ? 6 : 0,
                               bottomTrailingRadius: last ? 6 : 0, topTrailingRadius: first ? 6 : 0)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text(lang ?? "text").foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Button {
                UIPasteboard.general.string = full
                Haptics.send()
                withAnimation(.snappy) { copied = true }
                Task {
                    try? await Task.sleep(for: .seconds(1.6))
                    withAnimation(.snappy) { copied = false }
                }
            } label: {
                Label(copied ? "copied" : "copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                    .foregroundStyle(copied ? Theme.green : Theme.clay)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(minHeight: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(copied ? "Copied" : "Copy code")
        }
        .font(Theme.monoTiny)
        .padding(.horizontal, 10)
        .padding(.vertical, 2)
    }
}

/// Light colouring for code: comments, strings and numbers. Cheap regexes, cached per block.
enum CodeHighlight {
    @MainActor private static var cache = TwoGenerationCache<String, AttributedString>(limit: 300)

    private static let hashComments: Set<String> = ["sh", "bash", "zsh", "shell", "console", "py", "python", "rb",
                                                    "ruby", "yaml", "yml", "toml", "dockerfile", "make", "makefile",
                                                    "conf", "ini", "r", "perl", "pl", "nginx", "env"]
    private static let string = try! NSRegularExpression(pattern: #""(?:[^"\\\n]|\\.)*"|'(?:[^'\\\n]|\\.)*'|`[^`\n]*`"#)
    private static let number = try! NSRegularExpression(pattern: #"\b\d+(?:\.\d+)?\b"#)
    private static let slashComment = try! NSRegularExpression(pattern: #"(?m)(?<![:"'])//.*$|/\*[\s\S]*?\*/"#)
    private static let hashComment = try! NSRegularExpression(pattern: #"(?m)(?:^|\s)#(?!!).*$"#)
    private static let shellPrompt = try! NSRegularExpression(pattern: #"(?m)^\$ "#)

    @MainActor static func attributed(_ code: String, lang: String?) -> AttributedString {
        let key = (lang ?? "") + "\u{0}" + code
        if let hit = cache[key] { return hit }
        let l = lang?.lowercased() ?? ""
        var out: AttributedString
        if code.utf16.count > 20_000 || l == "text" || l == "txt" || l == "markdown" || l == "md" {
            out = AttributedString(code)
        } else {
            let ns = NSMutableAttributedString(string: code)
            let all = NSRange(location: 0, length: ns.length)
            func paint(_ re: NSRegularExpression, _ color: UIColor) {
                for m in re.matches(in: code, range: all) { ns.addAttribute(.foregroundColor, value: color, range: m.range) }
            }
            paint(number, UIColor(Theme.yellow))
            paint(string, UIColor(Theme.green))
            if hashComments.contains(l) { paint(hashComment, .secondaryLabel) } else { paint(slashComment, .secondaryLabel) }
            paint(shellPrompt, UIColor(Theme.clay))
            out = (try? AttributedString(ns, including: \.uiKit)) ?? AttributedString(code)
        }
        if code.utf16.count <= 20_000 {
            Markdown.mark(&out, out.startIndex..<out.endIndex, FileLinks.find(in: code, .codeBlock))
        }
        cache[key] = out
        return out
    }
}

/// A markdown table on a grid, scrolling sideways when it is wider than the screen.
struct MarkdownTable: View {
    let header: [String]
    let rows: [[String]]
    let inline: (String) -> AttributedString

    var body: some View {
        let columns = max(header.count, rows.map(\.count).max() ?? 0)
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                GridRow {
                    ForEach(0..<columns, id: \.self) { c in
                        Text(inline(c < header.count ? header[c] : "")).fontWeight(.semibold)
                    }
                }
                Rectangle().fill(Theme.hairline).frame(height: 1).gridCellUnsizedAxes(.horizontal)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(0..<columns, id: \.self) { c in
                            Text(inline(c < row.count ? row[c] : ""))
                        }
                    }
                }
            }
            .font(Theme.monoSmall)
            .padding(10)
        }
        .background(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.hairline))
    }
}

#Preview {
    ScrollView {
        MarkdownView(text: Fixtures.markdownReply).font(Theme.mono).padding()
    }
    .screenBackground()
}
