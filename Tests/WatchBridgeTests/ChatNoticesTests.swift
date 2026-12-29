import XCTest
@testable import WatchBridge
import WatchProtocol

final class ChatNoticesTests: XCTestCase {
    private func chat(_ id: String, _ a: SessionStatus.Activity, archived: Bool = false, openShell: Bool = false) -> SessionStatus {
        var s = SessionStatus(info: SessionInfo(id: id, cliSessionId: nil, priorCliSessionIds: [], profileId: "p", accountUuid: "a", title: id,
                                                cwd: "", model: nil, permissionMode: nil, lastActivityAt: Date(timeIntervalSince1970: 1),
                                                isArchived: archived, desktopError: nil, desktopErrorAt: nil, hasPendingPermission: false),
                              activity: a, tail: TranscriptTail(), tasks: [], tokens5h: 0, tokens7d: 0)
        if openShell { s.info.isShell = true; s.info.openInTerminal = true }
        return s
    }
    private static func account(_ chats: [SessionStatus]) -> AccountStatus {
        let none = LimitForecast(percent: nil, samplePercent: nil, sampleAt: nil, ratePerHour: 0, resetsAt: nil, resetsFirst: false)
        return AccountStatus(profile: Profile(id: "p", name: "Work", dataDir: URL(fileURLWithPath: "/tmp/p")), memberProfileIds: ["p"], alsoOpenIn: [],
                             accountUuid: "a", running: true, pid: nil, state: .free, limitedUntil: nil, limitKind: nil, fiveHour: none, weekly: none,
                             tokens5h: 0, tokens7d: 0, tokensPerHourNow: 0, sessions: chats, retryMode: .off)
    }
    private func snap(_ chats: [SessionStatus], queued: String? = nil) -> Snapshot {
        var s = Snapshot(at: Date(), accounts: [], queue: [], engineOwner: true, scanning: false)
        s.accounts = [Self.account(chats)]
        if let queued { s.replies = [QueuedReply(id: "q", chatId: queued, text: "go on", at: Date())] }
        return s
    }

    func testEveryChatThatFinishesOrFailsIsTold() {
        var l = ChatNoticeLedger()
        XCTAssertEqual(l.update(snap([chat("a", .working), chat("b", .waiting), chat("c", .failed), chat("d", .idle)])), [], "the first look tells nothing")
        let n = l.update(snap([chat("a", .idle), chat("b", .failed), chat("c", .failed), chat("d", .idle)]))
        XCTAssertEqual(n.map(\.session.id), ["a", "b"]); XCTAssertEqual(n.map(\.event), [.finished, .failed])
        XCTAssertEqual(l.update(snap([chat("a", .idle), chat("b", .failed)])), [], "once")
    }

    func testQuietCases() {
        var l = ChatNoticeLedger()
        _ = l.update(snap([chat("q", .working), chat("s", .working, openShell: true), chat("x", .working)]))
        let n = l.update(snap([chat("q", .idle), chat("s", .idle, openShell: true), chat("x", .idle, archived: true),
                               chat("old", .failed), chat("mine", .failed)], queued: "q"), used: ["mine"])
        XCTAssertEqual(n.map(\.session.id), ["mine"], "a queued reply, an open shell, an archived chat and an old failure that shows up stay quiet")
    }

    func testDeviceChoices() {
        var d = Device(id: "d", name: "iPhone", tokenHash: "", createdAt: Date())
        let done = ChatNoticeLedger.Notice(session: chat("a", .idle), event: .finished)
        XCTAssertTrue(d.wants(done, used: false, atMac: true), "every chat unless asked otherwise")
        d.notify = ["mineOnly": true]
        XCTAssertFalse(d.wants(done, used: false, atMac: false)); XCTAssertTrue(d.wants(done, used: true, atMac: false))
        d.notify = ["awayOnly": true]
        XCTAssertFalse(d.wants(done, used: true, atMac: true)); XCTAssertTrue(d.wants(done, used: false, atMac: false))
        d.notify = ["finished": false]
        XCTAssertFalse(d.wants(done, used: true, atMac: false))
        XCTAssertEqual(d.notifySettings, ["finished": false, "mineOnly": false, "awayOnly": false, "sound": true])
    }

    func testSoundCanBeOff() throws {
        var n = PushNote(category: PushCategory.chat, title: "t", body: "b")
        func aps() throws -> [String: Any] { try XCTUnwrap((JSONSerialization.jsonObject(with: n.payload()) as? [String: Any])?["aps"] as? [String: Any]) }
        XCTAssertEqual(try aps()["sound"] as? String, "default")
        n.silent = true
        XCTAssertNil(try aps()["sound"])
    }

    func testPreviewIsPlainWords() {
        XCTAssertEqual(PushNote.preview("## Done\n\n- **Merged** [PR 4](https://x.y/4)\n```sh\nls\n```\nNext: `swift test`"), "Done Merged PR 4 Next: swift test")
        XCTAssertNil(PushNote.preview("```\ncode\n```"))
        XCTAssertEqual(PushNote.preview(String(repeating: "a", count: 300))?.count, 181)
    }
}
