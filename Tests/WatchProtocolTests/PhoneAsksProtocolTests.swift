import XCTest
@testable import WatchProtocol

final class PhoneAsksProtocolTests: XCTestCase {
    private func prompt(_ id: String, _ t: Double, _ source: PendingPrompt.Source = .headless) -> PendingPrompt {
        PendingPrompt(id: id, chatId: "c", profileId: "p", chatTitle: "", toolName: "Bash", summary: id, source: source,
                      kind: .permission, at: Date(timeIntervalSince1970: t), viewOnly: false)
    }

    func testPromptsShowOneAtATimeOldestFirst() {
        let ps = [prompt("b", 2), prompt("a", 1), prompt("c", 3)]
        XCTAssertEqual(PromptQueue.next(ps, sent: { _ in false })?.prompt.id, "a")
        XCTAssertEqual(PromptQueue.next(ps, sent: { _ in false })?.total, 3)
        let after = PromptQueue.next(ps, sent: { $0.id == "a" })
        XCTAssertEqual(after?.prompt.id, "b"); XCTAssertEqual(after?.total, 2)
        XCTAssertEqual(PromptQueue.next(ps, sent: { _ in true })?.prompt.id, "c")
        XCTAssertNil(PromptQueue.next([], sent: { _ in false }))
    }

    func testBuddyTravelsInTheLiveState() throws {
        let base = Snapshot(at: Date(timeIntervalSince1970: 1), accounts: [], queue: [], engineOwner: true, scanning: false)
        var with = base; with.buddy = BuddySync(style: "pixel", ignored: ["x": Date(timeIntervalSince1970: 5)])
        let old = LiveEntities(snapshot: base).meta, new = LiveEntities(snapshot: with).meta
        let p = try XCTUnwrap(MetaPatch.between(old, new, includeAt: false))
        let sent = try WireCoder.decoder.decode(MetaPatch.self, from: WireCoder.encoder.encode(p))
        var m = old; sent.apply(to: &m)
        XCTAssertEqual(m.buddy, with.buddy)
        XCTAssertEqual(MetaPatch.between(new, old, includeAt: false)?.unset, ["buddy"])
        XCTAssertEqual(LiveEntities(snapshot: with).snapshot.buddy, with.buddy)
        XCTAssertEqual(try WireCoder.decoder.decode(Snapshot.self, from: WireCoder.encoder.encode(with)).buddy, with.buddy)
    }
}
