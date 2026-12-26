import QuickLook
import SwiftUI
import WatchProtocol

/// A file or folder of the Mac to show, as a chat names it.
struct FileRoute: Hashable, Identifiable {
    let chatId: String
    let ref: FileRef
    /// The folder of the file it was tapped in: relative links are looked up there first.
    var base: String?
    var id: Self { self }
}

extension View {
    /// File paths tapped in this view (`FileRef.url` links and file tool rows) open in the viewer.
    func opensFiles(chatId: String, _ file: Binding<FileRoute?>) -> some View {
        environment(\.openURL, OpenURLAction { url in
            guard let ref = FileRef(url: url) else { return .systemAction }
            file.wrappedValue = FileRoute(chatId: chatId, ref: ref)
            return .handled
        })
        .sheet(item: file) { FileViewer(route: $0) }
    }
}

/// The viewer sheet: the tapped file, and whatever is opened from it (a folder's files, links in a document).
struct FileViewer: View {
    let route: FileRoute
    @State private var path: [FileRoute] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack(path: $path) {
            page(route)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
                .navigationDestination(for: FileRoute.self) { page($0) }
        }
        .tint(Theme.clay)
    }

    private func page(_ r: FileRoute) -> some View { FilePage(route: r) { path.append($0) } }
}

private struct FilePage: View {
    let route: FileRoute
    let push: (FileRoute) -> Void
    @Environment(RemoteStore.self) private var store
    @State private var content: Content?
    @State private var failure: String?
    @State private var attempt = 0
    @AppStorage("file.showSource") private var showSource = false
    @State private var selecting: SelectableText?

    /// A loaded file, ready to draw.
    struct Content {
        enum Body {
            case folder(FolderListing)
            case text([String], lang: String?, whole: String)
            /// Rendered, with its source a tap away.
            case markdown([TranscriptLayout.Piece], source: [String], whole: String)
            /// Drawn by Quick Look (pdf, images, office, video, web pages); the source too when it is text.
            case preview(source: [String]?, lang: String?, whole: String)
        }
        var path: String
        var body: Body
        var copy: ViewedCopy?
        var hasSource: Bool {
            switch body {
            case .markdown: true
            case .preview(let s, _, _): s != nil
            default: false
            }
        }
        var folder: String { (path as NSString).deletingLastPathComponent }
    }

    var body: some View {
        Group {
            if let content {
                draw(content)
            } else if let failure {
                VStack(alignment: .leading, spacing: 10) {
                    StatusLine(ok: false, text: failure)
                    Text(route.ref.path).font(Theme.monoTiny).foregroundStyle(.secondary).textSelection(.enabled)
                    Button("↻ try again") { attempt += 1 }.buttonStyle(.clayLink)
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                LoadingLine(text: "getting it from the Mac…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .screenBackground()
        .navigationTitle(((content?.path ?? route.ref.path) as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if let content {
                    if content.hasSource {
                        Button { showSource.toggle() } label: { Image(systemName: showSource ? "doc.richtext" : "chevron.left.forwardslash.chevron.right") }
                            .accessibilityLabel(showSource ? "Show the page" : "Show the source")
                    }
                    if let copy = content.copy { ShareLink(item: copy.url) }
                }
            }
        }
        .environment(\.openURL, OpenURLAction { url in
            guard let ref = FileRef(url: url) else { return .systemAction }
            push(FileRoute(chatId: route.chatId, ref: ref, base: content?.folder))
            return .handled
        })
        .sheet(item: $selecting) { SelectTextSheet(text: $0.text) }
        .task(id: attempt) { if content == nil { await load() } }
    }

    @ViewBuilder private func draw(_ c: Content) -> some View {
        switch c.body {
        case .folder(let l): folder(l)
        case .text(let lines, let lang, let whole): SourceView(lines: lines, lang: lang, line: route.ref.line, select: { select(whole) })
        case .markdown(let pieces, let source, let whole):
            if showSource || route.ref.line != nil {
                SourceView(lines: source, lang: "md", line: route.ref.line, select: { select(whole) })
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(pieces.enumerated()), id: \.offset) { _, piece in
                            switch piece {
                            case .block(let b): MarkdownBlockView(block: b).padding(.top, 10)
                            case .code(let lang, let text, let first, let last, let full):
                                CodeSlice(lang: lang, code: text, full: full, first: first, last: last).padding(.top, first ? 10 : 0)
                            }
                        }
                    }
                    .font(Theme.mono)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 24)
                    .contextMenu { Button { select(whole) } label: { Label("Select text…", systemImage: "selection.pin.in.out") } }
                }
            }
        case .preview(let source, let lang, let whole):
            if let source, showSource || route.ref.line != nil {
                SourceView(lines: source, lang: lang, line: route.ref.line, select: { select(whole) })
            } else if let copy = c.copy {
                QuickLookView(url: copy.url).ignoresSafeArea(edges: .bottom)
            }
        }
    }

    private func select(_ text: String) { selecting = SelectableText(text: text) }

    private func folder(_ l: FolderListing) -> some View {
        List {
            if l.entries.isEmpty { EmptyNote(text: "empty folder") }
            ForEach(l.entries) { e in
                Button {
                    push(FileRoute(chatId: route.chatId, ref: FileRef(path: l.path + "/" + e.name)))
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: e.isFolder ? "folder" : "doc").foregroundStyle(e.isFolder ? Theme.clay : .secondary).frame(width: 20)
                        Text(e.name).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        Text(e.isFolder ? "›" : ByteCountFormatter.string(fromByteCount: Int64(e.size), countStyle: .file))
                            .font(Theme.monoTiny).foregroundStyle(.secondary).fixedSize()
                    }
                    .font(Theme.monoSmall)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if l.truncated { Text("Only the first \(l.entries.count) are listed").font(Theme.monoTiny).foregroundStyle(.secondary) }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private func load() async {
        failure = nil
        do {
            let got = try await store.file(chatId: route.chatId, path: route.ref.path, base: route.base)
            content = try await Task.detached(priority: .userInitiated) { try await Self.prepare(got) }.value
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            if case RemoteError.server(404, "Not found") = error {
                failure = "The Mac's Session Watch is too old to send files. Update it on the Mac, then try again."
            } else {
                failure = error.localizedDescription
            }
        }
    }

    // MARK: Which way to draw it

    /// Text past this size goes to Quick Look.
    private nonisolated static let maxText = 4 << 20
    /// Text files that are better looked at than read.
    private nonisolated static let rendered: Set<String> = ["html", "htm", "svg", "csv", "tsv", "rtf"]

    private nonisolated static func prepare(_ v: ViewedFile) async throws -> Content {
        switch v {
        case .folder(let l): return Content(path: l.path, body: .folder(l))
        case .file(let path, let data):
            let copy = try ViewedCopy(data, name: (path as NSString).lastPathComponent)
            let ext = (path as NSString).pathExtension.lowercased()
            guard data.count <= maxText, !data.contains(0), let text = String(data: data, encoding: .utf8) else {
                return Content(path: path, body: .preview(source: nil, lang: nil, whole: ""), copy: copy)
            }
            let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            if ext == "md" || ext == "markdown" {
                let pieces = await TranscriptLayout.pieces(text)
                return Content(path: path, body: .markdown(pieces, source: lines, whole: text), copy: copy)
            }
            if rendered.contains(ext) { return Content(path: path, body: .preview(source: lines, lang: ext, whole: text), copy: copy) }
            return Content(path: path, body: .text(lines, lang: ext, whole: text), copy: copy)
        }
    }
}

/// Text with line numbers; long lines wrap. Each line is a row, so a file of any length opens at once.
private struct SourceView: View {
    let lines: [String]
    let lang: String?
    let line: Int?
    let select: () -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(lines.indices, id: \.self) { i in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            // As wide as the last line's number, at any text size.
                            Text(String(lines.count)).hidden()
                                .overlay(alignment: .trailing) { Text(String(i + 1)).foregroundStyle(.tertiary).fixedSize() }
                                .fixedSize()
                                .accessibilityHidden(true)
                            Text(CodeHighlight.attributed(String(lines[i].prefix(4000)), lang: lang))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.vertical, 1)
                        .padding(.horizontal, 10)
                        .background(line == i + 1 ? Theme.clay.opacity(0.2) : .clear)
                        .contentShape(Rectangle())
                        .contextMenu {
                            Button { UIPasteboard.general.string = lines[i] } label: { Label("Copy line", systemImage: "doc.on.doc") }
                            Button(action: select) { Label("Select text…", systemImage: "selection.pin.in.out") }
                        }
                    }
                }
                .font(Theme.monoSmall)
                .padding(.vertical, 8)
            }
            .task {
                guard let line, lines.indices.contains(line - 1) else { return }
                try? await Task.sleep(for: .milliseconds(150))   // after the first layout
                proxy.scrollTo(line - 1, anchor: .center)
            }
        }
    }
}

/// The phone's copy of a file, for Quick Look and sharing. Encrypted while the phone is locked, and deleted with the
/// page that shows it (or at the next launch's first file).
final class ViewedCopy: Sendable {
    let url: URL
    private let dir: URL
    private static let root: URL = {
        let r = FileManager.default.temporaryDirectory.appendingPathComponent("viewed")
        try? FileManager.default.removeItem(at: r)
        return r
    }()

    init(_ data: Data, name: String) throws {
        dir = Self.root.appendingPathComponent(UUID().uuidString)
        url = dir.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try data.write(to: url, options: .completeFileProtection)
    }

    deinit { try? FileManager.default.removeItem(at: dir) }
}

private struct QuickLookView: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Source { Source(url) }
    func makeUIViewController(context: Context) -> QLPreviewController {
        let c = QLPreviewController()
        c.dataSource = context.coordinator
        return c
    }
    func updateUIViewController(_ c: QLPreviewController, context: Context) {}

    final class Source: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(_ url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url as NSURL }
    }
}

extension RemoteStore {
    /// A file or folder from the chat's Mac (samples in the demo).
    func file(chatId: String, path: String, base: String?) async throws -> ViewedFile {
        if isPreview { return Fixtures.file(path) }
        guard let client = mac(for: chatId)?.client else { throw RemoteError.unreachable("This chat's Mac isn't connected.") }
        return try await client.file(chatId: MacScope.raw(chatId), path: path, base: base)
    }
}

extension Fixtures {
    static func file(_ path: String) -> ViewedFile {
        let full = path.hasPrefix("/") || path.hasPrefix("~") ? path : "/Users/rashid/Development/claude-watch/" + path
        if path.hasSuffix("/") {
            return .folder(FolderListing(path: String(full.dropLast()), entries: [
                .init(name: "specs", isFolder: true, size: 0), .init(name: "relay.md", isFolder: false, size: 2140),
                .init(name: "check.sh", isFolder: false, size: 310),
            ]))
        }
        switch (path as NSString).pathExtension {
        case "md": return .file(path: full, data: Data((markdownReply + "\n\nSee [the script](check.sh:3).").utf8))
        case "html": return .file(path: full, data: Data("<h1>Relay report</h1><p>All records are fine.</p>".utf8))
        default:
            let code = "#!/bin/sh\n# Checks the relay's records\n" + (1...60).map { "echo \"check \($0)\"" }.joined(separator: "\n")
            return .file(path: full, data: Data(code.utf8))
        }
    }
}
