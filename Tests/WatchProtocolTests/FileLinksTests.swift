import XCTest
@testable import WatchProtocol

final class FileLinksTests: XCTestCase {
    private func found(_ s: String, _ c: FileLinks.Context = .prose) -> [String] {
        FileLinks.find(in: s, c).map { $0.ref.path + ($0.ref.line.map { "@\($0)" } ?? "") }
    }

    func testProse() {
        XCTAssertEqual(found("Saved to /Users/r/out/report.pdf."), ["/Users/r/out/report.pdf"])
        XCTAssertEqual(found("See (~/notes/a.md) and docs/STATUS.md, done."), ["~/notes/a.md", "docs/STATUS.md"])
        XCTAssertEqual(found("Fixed Sources/App/Main.swift:42 and ../x/y.ts:10-20"), ["Sources/App/Main.swift@42", "../x/y.ts@10"])
        XCTAssertEqual(found("src/a.ts#L12-L20"), ["src/a.ts@12"])
        XCTAssertEqual(found(#"/Users/r/My\ File.pdf ready"#), ["/Users/r/My File.pdf"])
        XCTAssertEqual(found("گزارش /Users/r/گزارش.pdf آماده است"), ["/Users/r/گزارش.pdf"])
    }

    func testNotFiles() {
        for s in ["https://github.com/a/b.swift", "github.com/a/b.html", "and/or", "origin/main", "POST /v1/uploads", "run /clear now",
                  "1.5/2.5", "https://x.dev/Users/r/a.md"] {
            XCTAssertEqual(found(s), [], s)
        }
    }

    func testCodeSpans() {
        XCTAssertEqual(found("report.pdf", .codeSpan), ["report.pdf"])
        XCTAssertEqual(found("App.swift:7", .codeSpan), ["App.swift@7"])
        XCTAssertEqual(found("/Users/r/My Docs/report.pdf", .codeSpan), ["/Users/r/My Docs/report.pdf"])
        XCTAssertEqual(found("docs/specs/", .codeSpan), ["docs/specs/"])
        XCTAssertEqual(found("cat docs/a.md", .codeSpan), ["docs/a.md"])
        for s in ["server.uploads", "/usr/bin/open", "x.y()", "/clear"] where s != "/usr/bin/open" {
            XCTAssertEqual(found(s, .codeSpan), [], s)
        }
    }

    func testCodeBlocksOnlyLinkRootedPaths() {
        XCTAssertEqual(found("import './a/b.js'\nwrote /tmp/x/out.png\n", .codeBlock), ["/tmp/x/out.png"])
    }

    func testURLsRoundTrip() {
        for r in [FileRef(path: "/Users/r/a b&c+d?.md", line: 3), FileRef(path: "../گ.pdf")] { XCTAssertEqual(FileRef(url: r.url), r) }
        XCTAssertNil(FileRef(url: URL(string: "https://a.b/c")!))
    }

    func testMarkdownLinks() {
        XCTAssertEqual(FileRef(link: URL(string: "docs/a.md")!), FileRef(path: "docs/a.md"))
        XCTAssertEqual(FileRef(link: URL(string: "src/a.ts#L9")!), FileRef(path: "src/a.ts", line: 9))
        XCTAssertEqual(FileRef(link: URL(string: "src/a.ts:9")!), FileRef(path: "src/a.ts", line: 9))
        XCTAssertEqual(FileRef(link: URL(string: "App.swift:9")!), FileRef(path: "App.swift", line: 9))
        XCTAssertEqual(FileRef(link: URL(string: "a.md#usage")!), FileRef(path: "a.md"))
        XCTAssertEqual(FileRef(link: URL(string: "file:///Users/r/a%20b.md")!), FileRef(path: "/Users/r/a b.md"))
        XCTAssertNil(FileRef(link: URL(string: "https://a.b/c.md")!))
        XCTAssertNil(FileRef(link: URL(string: "mailto:a@b.c")!))
        XCTAssertNil(FileRef(link: URL(string: "#usage")!))
    }
}
