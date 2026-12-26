import XCTest
import WatchProtocol
@testable import WatchCore

final class FileAccessTests: XCTestCase {
    var home: String!, proj: String!

    override func setUpWithError() throws {
        let t = FileManager.default.temporaryDirectory.appendingPathComponent("fa-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: t, withIntermediateDirectories: true)
        home = FileAccess.realPath(t.path)!
        proj = home + "/proj"
        for f in ["proj/docs/a.md", "proj/.env", "proj/.env.example", "proj/key.pem", "Downloads/out.pdf", "Downloads/out.pdf.bak",
                  "Downloads/my file.pdf", "other/deep/report.html", ".ssh/config", "support/devices.json", "support/uploads/1/x.png"] {
            try write(f, f == "proj/key.pem" ? "-----BEGIN RSA PRIVATE KEY-----\nabc" : "content of " + f)
        }
    }
    override func tearDown() { try? FileManager.default.removeItem(atPath: home) }

    private func write(_ f: String, _ s: String) throws {
        let u = URL(fileURLWithPath: home + "/" + f)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(s.utf8).write(to: u)
    }

    private func access(_ texts: [String] = [], cwds: [String]? = nil, opened: [String] = [], maxBytes: Int = 1000) throws -> FileAccess {
        let lines = try texts.map { t in
            String(decoding: try JSONSerialization.data(withJSONObject: ["text": t], options: .withoutEscapingSlashes), as: UTF8.self)
        }
        try write("t.jsonl", lines.joined(separator: "\n"))
        return FileAccess(folders: cwds ?? [proj], record: URL(fileURLWithPath: home + "/t.jsonl"), opened: opened, home: home,
                          support: home + "/support", maxBytes: maxBytes)
    }

    private func path(_ r: Result<FileAccess.Found, FileAccess.Refusal>) -> String? {
        switch r {
        case .success(.file(let p, _)): String(FileAccess.realPath(p)!.dropFirst(home.count + 1))
        case .success(.folder(let l)): "folder " + FileAccess.realPath(l.path)!.dropFirst(home.count + 1)
        case .failure: nil
        }
    }
    private func status(_ r: Result<FileAccess.Found, FileAccess.Refusal>) -> Int? {
        if case .failure(let e) = r { e.status } else { nil }
    }

    func testInsideTheChatsFolder() throws {
        let a = try access()
        XCTAssertEqual(path(a.find("docs/a.md")), "proj/docs/a.md")
        XCTAssertEqual(path(a.find("~/proj/docs/a.md")), "proj/docs/a.md")
        XCTAssertEqual(path(a.find("a.md", base: proj + "/docs")), "proj/docs/a.md")
        XCTAssertEqual(path(a.find("docs/")), "folder proj/docs")
        XCTAssertEqual(status(a.find("docs/missing.md")), 404)
    }

    func testOutsideNeedsAMention() throws {
        let pdf = home + "/Downloads/out.pdf"
        XCTAssertEqual(status(try access().find(pdf)), 403)
        XCTAssertEqual(status(try access().find("../Downloads/out.pdf")), 403)
        for t in ["Saved:\n" + pdf, "at \(pdf).", "`~/Downloads/out.pdf`"] {
            XCTAssertEqual(path(try access([t]).find(pdf)), "Downloads/out.pdf", t)
        }
        XCTAssertEqual(status(try access([pdf + ".bak"]).find(pdf)), 403)
        XCTAssertEqual(status(try access(["/backup" + pdf]).find(pdf)), 403)
        // A file's path in the chat doesn't open the folders above it, or the files next to it.
        XCTAssertEqual(status(try access([pdf]).find(home + "/Downloads")), 403)
        XCTAssertEqual(status(try access([pdf]).find(home + "/Downloads/my file.pdf")), 403)
        let spaced = home + "/Downloads/my file.pdf"
        XCTAssertEqual(path(try access([spaced.replacingOccurrences(of: " ", with: "\\ ")]).find(spaced)), "Downloads/my file.pdf")
        XCTAssertEqual(path(try access(opened: [pdf]).find(pdf)), "Downloads/out.pdf")
    }

    func testAFolderNamedInTheChatOpensWithWhatIsInIt() throws {
        let other = home + "/other"
        for t in ["Backup is in `\(other)`", "see \(other)/", "in ~/other.", "~/other/\nnext"] {
            let a = try access([t])
            XCTAssertEqual(path(a.find(other)), "folder other", t)
            XCTAssertEqual(path(a.find("~/other/")), "folder other", t)
            XCTAssertEqual(path(a.find(other + "/deep")), "folder other/deep", t)
            XCTAssertEqual(path(a.find(other + "/deep/report.html")), "other/deep/report.html", t)
            XCTAssertEqual(status(a.find(home + "/Downloads/out.pdf")), 403, t)
        }
        XCTAssertEqual(status(try access([other + "wise"]).find(other)), 403)
    }

    func testANamedFolderDoesNotOpenHomeOrSecretsOrLinksOut() throws {
        try write("Library/Mail/m.txt", "x")
        try write("other/.env", "A=1")
        try FileManager.default.createSymbolicLink(atPath: home + "/other/out.pdf", withDestinationPath: home + "/Downloads/out.pdf")
        let a = try access(["\(home!) \(home!)/ ~/ / /private ~/Library ~/other ~/.ssh ~/support"])
        for f in ["", "/Library", "/Library/Mail/m.txt", "/Downloads/out.pdf", "/other/.env", "/other/out.pdf", "/.ssh", "/.ssh/config", "/support"] {
            XCTAssertEqual(status(a.find(home + f)), 403, f)
        }
    }

    func testAShortNameFindsTheFullPathInTheChat() throws {
        let a = try access(["Wrote it.\n\(home!)/other/deep/report.html"])
        XCTAssertEqual(path(a.find("report.html")), "other/deep/report.html")
        XCTAssertEqual(path(a.find("deep/report.html")), "other/deep/report.html")
    }

    func testSecretsAreNeverSent() throws {
        let all = [".env", "key.pem", home + "/.ssh/config", home + "/support/devices.json"]
        let a = try access(all, opened: all)
        for f in all { XCTAssertEqual(status(a.find(f)), 403, f) }
        XCTAssertEqual(path(a.find(".env.example")), "proj/.env.example")
        XCTAssertEqual(path(try access([home + "/support/uploads/1/x.png"]).find(home + "/support/uploads/1/x.png")), "support/uploads/1/x.png")
        guard case .success(.folder(let l)) = a.find(proj) else { return XCTFail() }
        XCTAssertEqual(l.entries.map(\.name), ["docs", ".env.example", "key.pem"])
    }

    func testASymlinkDoesNotLeadOut() throws {
        try FileManager.default.createSymbolicLink(atPath: proj + "/out.txt", withDestinationPath: home + "/Downloads/out.pdf")
        try FileManager.default.createSymbolicLink(atPath: proj + "/conf.txt", withDestinationPath: home + "/.ssh/config")
        XCTAssertEqual(status(try access().find("out.txt")), 403)
        XCTAssertEqual(status(try access([proj + "/conf.txt"]).find("conf.txt")), 403)
    }

    func testTheHomeFolderIsNotAChatsFolder() throws {
        for f in [home!, "/", (home as NSString).deletingLastPathComponent] {
            XCTAssertEqual(status(try access(cwds: [f]).find(home + "/Downloads/out.pdf")), 403, f)
        }
    }

    func testSizeAndKind() throws {
        XCTAssertEqual(status(try access(maxBytes: 3).find("docs/a.md")), 413)
        mkfifo(proj + "/pipe", 0o600)
        XCTAssertEqual(status(try access().find("pipe")), 400)
    }

    func testWorkingFoldersNewestFirst() {
        let d = Data(#"{"cwd":"/a"}\#n{"cwd":"/b \"q\""}\#n{"cwd":"/a"}\#n"#.utf8)
        XCTAssertEqual(FileAccess.workingFolders(in: d), ["/a", "/b \"q\""])
    }
}
