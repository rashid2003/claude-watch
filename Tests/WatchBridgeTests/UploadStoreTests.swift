import XCTest
@testable import WatchBridge
import WatchProtocol

final class UploadStoreTests: XCTestCase {
    var root: URL!
    let fm = FileManager.default

    override func setUp() {
        root = fm.temporaryDirectory.appendingPathComponent("uploads-\(UUID().uuidString)")
    }

    override func tearDown() { try? fm.removeItem(at: root) }

    func testSavesUnderAFreshIdAndFindsItAgain() throws {
        let store = UploadStore(root: root)
        let s = try store.save(Data("hello".utf8), filename: "notes.txt", contentType: "text/plain")
        XCTAssertTrue(UploadStore.isId(s.id))
        XCTAssertEqual(s.name, "notes.txt")
        XCTAssertEqual(s.size, 5)
        XCTAssertEqual(s.url.path, root.standardizedFileURL.appendingPathComponent(s.id).appendingPathComponent("notes.txt").path)
        XCTAssertEqual(try Data(contentsOf: s.url), Data("hello".utf8))
        XCTAssertEqual(store.file(s.id), s.url)
        XCTAssertEqual(try fm.attributesOfItem(atPath: s.url.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(try fm.attributesOfItem(atPath: s.url.deletingLastPathComponent().path)[.posixPermissions] as? Int, 0o700)

        let other = try store.save(Data("x".utf8), filename: "notes.txt")
        XCTAssertNotEqual(other.id, s.id, "same name, own folder")
    }

    func testSizeCap() throws {
        let store = UploadStore(root: root, maxBytes: 10)
        XCTAssertNoThrow(try store.save(Data(count: 10), filename: "a.bin"))
        XCTAssertThrowsError(try store.save(Data(count: 11), filename: "b.bin")) {
            XCTAssertEqual($0 as? UploadStore.UploadError, .tooLarge(max: 10))
        }
        XCTAssertThrowsError(try store.save(Data(), filename: "c.bin")) { XCTAssertEqual($0 as? UploadStore.UploadError, .empty) }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path).count, 1, "refused uploads leave nothing behind")
    }

    func testSanitizing() {
        func s(_ name: String?, _ type: String? = nil) -> String { UploadStore.sanitize(name, contentType: type) }
        XCTAssertEqual(s("photo.jpg"), "photo.jpg")
        XCTAssertEqual(s("../../etc/passwd"), "passwd")
        XCTAssertEqual(s("..\\..\\boot.ini"), "boot.ini")
        XCTAssertEqual(s("/Users/x/Desktop/report final.pdf"), "report final.pdf")
        XCTAssertEqual(s(".."), "file")
        XCTAssertEqual(s("."), "file")
        XCTAssertEqual(s(". .hidden"), "hidden")
        XCTAssertEqual(s(".env"), "env")
        XCTAssertEqual(s("a:b\u{0}c\nd\u{202E}gpj.exe"), "a_b_c_d_gpj.exe")
        XCTAssertEqual(s("   "), "file")
        XCTAssertEqual(s(nil, "image/png"), "file.png")
        XCTAssertEqual(s("IMG_0001", "image/jpeg; charset=binary"), "IMG_0001.jpg")
        XCTAssertEqual(s("IMG_0001.HEIC", "image/jpeg"), "IMG_0001.HEIC", "a name's own extension wins")
        XCTAssertEqual(s("data", "application/x-unknown"), "data")
        XCTAssertEqual(s("Résumé – 2026.pdf"), "Résumé – 2026.pdf")

        let long = s(String(repeating: "a", count: 300) + ".png")
        XCTAssertEqual(long.count, 100)
        XCTAssertTrue(long.hasSuffix(".png"))
        let wide = s(String(repeating: "😀", count: 90) + ".png")
        XCTAssertLessThanOrEqual(wide.utf8.count, 204)
        XCTAssertTrue(wide.hasSuffix(".png"))
    }

    func testUnknownMalformedAndTraversingIdsResolveToNothing() throws {
        let store = UploadStore(root: root)
        let s = try store.save(Data("x".utf8), filename: "a.txt")
        XCTAssertNil(store.file("0123456789abcdef01234567"))
        for bad in ["", "..", "../" + s.id, s.id + "/..", s.id.uppercased(), String(s.id.dropLast()), "/etc", "zzzzzzzzzzzzzzzzzzzzzzzz"] {
            XCTAssertNil(store.file(bad), bad)
        }
        // A planted folder that isn't an id is ignored, and an id folder holding only a folder gives nothing.
        let planted = root.appendingPathComponent("abcdef012345abcdef012345/inner", isDirectory: true)
        try fm.createDirectory(at: planted, withIntermediateDirectories: true)
        XCTAssertNil(store.file("abcdef012345abcdef012345"))
    }

    func testFilesKeepsTheOrderAndNamesTheFirstMissingId() throws {
        let store = UploadStore(root: root)
        let a = try store.save(Data("a".utf8), filename: "a.txt"), b = try store.save(Data("b".utf8), filename: "b.png")
        XCTAssertEqual(try store.files([b.id, a.id]).get(), [b.url, a.url])
        let gone = "0123456789abcdef01234567"
        XCTAssertEqual(store.files([a.id, gone, "nope"]), .failure(.gone(id: gone)))
    }

    func testCleanupRemovesUploadsOlderThanAWeek() throws {
        let store = UploadStore(root: root)
        let now = Date()
        let old = try store.save(Data("old".utf8), filename: "old.txt"), fresh = try store.save(Data("new".utf8), filename: "new.txt")
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-8 * 86400)], ofItemAtPath: old.url.deletingLastPathComponent().path)
        XCTAssertNil(store.file(old.id, now: now), "expired uploads don't resolve even before a cleanup")
        XCTAssertEqual(store.cleanup(now: now), 1)
        XCTAssertFalse(fm.fileExists(atPath: old.url.deletingLastPathComponent().path))
        XCTAssertEqual(store.file(fresh.id, now: now), fresh.url)
        XCTAssertEqual(store.cleanup(now: now.addingTimeInterval(8 * 86400)), 1)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path), [])
    }

    func testUsingAnUploadKeepsItAnotherWeek() throws {
        let store = UploadStore(root: root)
        let now = Date()
        let s = try store.save(Data("x".utf8), filename: "a.txt")
        let dir = s.url.deletingLastPathComponent().path
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-6 * 86400)], ofItemAtPath: dir)
        XCTAssertNoThrow(try store.files([s.id], now: now).get())
        XCTAssertEqual(store.cleanup(now: now.addingTimeInterval(3 * 86400)), 0)
    }

    func testTheOldestGoWhenAllTogetherPassTheTotalCap() throws {
        let store = UploadStore(root: root, maxBytes: 10, maxTotalBytes: 25)
        let now = Date()
        let a = try store.save(Data(count: 10), filename: "a", now: now)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-60)], ofItemAtPath: a.url.deletingLastPathComponent().path)
        let b = try store.save(Data(count: 10), filename: "b", now: now)
        let c = try store.save(Data(count: 10), filename: "c", now: now)
        XCTAssertNil(store.file(a.id), "the oldest made room")
        XCTAssertNotNil(store.file(b.id))
        XCTAssertNotNil(store.file(c.id))
    }
}
