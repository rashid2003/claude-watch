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
}
