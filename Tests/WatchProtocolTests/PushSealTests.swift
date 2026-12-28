import XCTest
@testable import WatchProtocol

final class PushSealTests: XCTestCase {
    let key = PushSeal.newKey(), text = Data("Allow Bash: rm -rf build — پښتو".utf8)

    func testOpensOnlyWithItsKeyAndPurpose() throws {
        let s = try XCTUnwrap(PushSeal.seal(text, key: key, .note))
        XCTAssertEqual(PushSeal.open(s, key: key, .note), text)
        XCTAssertNil(PushSeal.open(s, key: PushSeal.newKey(), .note))
        XCTAssertNil(PushSeal.open(s, key: key, .activity))
        XCTAssertNotEqual(PushSeal.seal(text, key: key, .note), s, "a fresh nonce each time")
    }

    func testRefusesWhatWasChanged() throws {
        var d = try XCTUnwrap(Data(base64Encoded: XCTUnwrap(PushSeal.seal(text, key: key, .note))))
        d[d.count - 1] ^= 1
        XCTAssertNil(PushSeal.open(d.base64EncodedString(), key: key, .note))
        for bad in ["", "AQ==", "not base64!"] { XCTAssertNil(PushSeal.open(bad, key: key, .note)) }
        XCTAssertNil(PushSeal.seal(text, key: "short", .note))
        XCTAssertFalse(PushSeal.isKey("short"))
    }

    func testSealedLengthIsExact() throws {
        for n in [0, 1, 2, 3, 100, 3000] {
            let d = Data((0..<n).map { _ in UInt8.random(in: 0...255) })
            XCTAssertEqual(try XCTUnwrap(PushSeal.seal(d, key: key, .note)).count, PushSeal.sealedLength(d))
        }
    }

    // MARK: Which notifications a chat clears

    func testANotificationBelongsToItsChatOnItsMac() {
        let keys = ["dev-1", "dev-2"]
        func about(_ info: [AnyHashable: Any], _ chat: String) -> Bool { MacRoute.notification(info, isAbout: chat, keys: keys) }
        let first: [AnyHashable: Any] = ["chatId": "c1", PushKey.device: "dev-1"]
        let second: [AnyHashable: Any] = ["chatId": "c1", PushKey.device: "dev-2"]
        XCTAssertTrue(about(first, "c1"))
        XCTAssertFalse(about(first, "c2"))
        XCTAssertFalse(about(second, "c1"), "the same id on another Mac")
        XCTAssertTrue(about(second, MacScope.scope("c1", "dev-2")))
        XCTAssertTrue(about(["chatId": MacScope.scope("c1", "dev-2"), "scoped": true], MacScope.scope("c1", "dev-2")), "the app's own note")
        XCTAssertFalse(about([:], "c1"))
    }

    func testPlainNotesAreTheOnesThatNameNothing() {
        XCTAssertTrue(MacRoute.isPlain(notification: ["aps": [:], "sealed": "x"]))
        XCTAssertFalse(MacRoute.isPlain(notification: ["chatId": "c1"]))
        XCTAssertFalse(MacRoute.isPlain(notification: [PushKey.device: "dev-1"]), "a low memory note stays")
    }
}
