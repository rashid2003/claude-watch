import XCTest
@testable import WatchBridge
import WatchProtocol

/// The Mac's own pushes through a running relay to a fake Apple. Started by the relay's smoke test:
///
///     cd relay && THEN="swift test --package-path .. --filter RelayPushLiveTests" npm run smoke:push
final class RelayPushLiveTests: XCTestCase {
    func testEveryKindOfPushIsTaken() throws {
        guard let relay = ProcessInfo.processInfo.environment["PUSH_RELAY_URL"] else { throw XCTSkip("PUSH_RELAY_URL not set") }
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz234567")
        let identity = RelayIdentity(macId: String((0..<26).map { _ in alphabet.randomElement()! }),
                                     macSecret: String(repeating: "s", count: 43), staticKey: "")
        let p = Pusher(endpoint: .init(relay: relay, identity: identity))
        var failures: [String] = []
        p.onError = { failures.append($0) }
        var d = Device(id: "dev-1", name: "iPhone", tokenHash: "", createdAt: Date())
        d.apnsToken = String(repeating: "ab", count: 32); d.pushKey = PushSeal.newKey()
        let limits = LiveLimits(accounts: [.init(id: "a", name: "Work", state: .working, five: 40, week: 20)], updated: 1_800_000_000)

        for event in [ActivityPush.Event.start, .update, .end] {
            let done = expectation(description: event.rawValue)
            p.send(ActivityPush(event: event, state: limits, macName: "Mac", important: true, now: Date()), token: d.apnsToken!, to: d,
                   gone: { XCTFail("gone") }, done: { XCTAssertEqual($0, 200); done.fulfill() })
            wait(for: [done], timeout: 15)
        }
        for send in [{ p.send(PushNote(category: PushCategory.chat, title: "t", body: "b", collapseId: "chat-1"), to: d) },
                     { p.sendClear(promptIds: ["p1"], to: d) }] {
            let before = p.lastDeliveredAt
            send()
            let until = Date().addingTimeInterval(15)
            while p.lastDeliveredAt == before, failures.isEmpty, Date() < until { Thread.sleep(forTimeInterval: 0.02) }
            XCTAssertNotEqual(p.lastDeliveredAt, before)
        }
        XCTAssertEqual(failures, [])
    }
}
