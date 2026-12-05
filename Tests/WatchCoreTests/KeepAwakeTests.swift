import XCTest
import WatchProtocol
@testable import WatchCore

final class KeepAwakeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_600_000)

    private func snapshot(_ activity: SessionStatus.Activity, prompt: Bool = false, work: LiveWork? = nil) -> Snapshot {
        let info = SessionInfo(id: "local_1", cliSessionId: "c1", priorCliSessionIds: [], profileId: "account-1",
                               accountUuid: "a", title: "Fix bug", cwd: "/tmp/x", model: nil, permissionMode: nil,
                               lastActivityAt: now, isArchived: false, desktopError: nil, desktopErrorAt: nil,
                               hasPendingPermission: false)
        let s = SessionStatus(info: info, activity: activity, tail: TranscriptTail(), tasks: [], tokens5h: 0, tokens7d: 0, work: work)
        let a = AccountStatus(profile: Profile(id: "account-1", name: "Work", dataDir: URL(fileURLWithPath: "/tmp/a")),
                              memberProfileIds: ["account-1"], alsoOpenIn: [], accountUuid: "u1", running: true, pid: nil,
                              state: .free, limitedUntil: nil, limitKind: nil, fiveHour: LimitForecast(percent: 10),
                              weekly: LimitForecast(percent: 10), tokens5h: 0, tokens7d: 0, tokensPerHourNow: 0,
                              sessions: [s], retryMode: .ui)
        var snap = Snapshot(at: now, accounts: [a], queue: [], engineOwner: true, scanning: false)
        if prompt {
            snap.prompts = [PendingPrompt(id: "p", chatId: "local_1", profileId: "account-1", chatTitle: "Fix bug",
                                          toolName: "Bash", summary: "ls", source: .desktop, at: now)]
        }
        return snap
    }

    func testChatsRunningKeepsAwakeOnBatteryByDefault() {
        let cfg = Config()
        XCTAssertEqual(KeepAwake.reason(cfg, paired: true, onAC: false, snapshot: snapshot(.working)), .chatsRunning)
        XCTAssertEqual(KeepAwake.reason(cfg, paired: true, onAC: false, snapshot: snapshot(.waiting)), .chatsRunning)
        XCTAssertEqual(KeepAwake.reason(cfg, paired: true, onAC: false, snapshot: snapshot(.idle, prompt: true)), .chatsRunning)
        XCTAssertNil(KeepAwake.reason(cfg, paired: true, onAC: false, snapshot: snapshot(.idle)))
        XCTAssertNil(KeepAwake.reason(cfg, paired: true, onAC: true, snapshot: snapshot(.failed)))
    }

    func testBackgroundAgentsAfterTheAnswerKeepAwake() {
        // The turn is over (idle), but agents it started still run in the chat's process.
        let agent = AgentRun(id: "toolu_1", description: "Mobile redesign", background: true, startedAt: now)
        XCTAssertEqual(KeepAwake.reason(Config(), paired: true, onAC: false, snapshot: snapshot(.idle, work: LiveWork(agents: [agent]))),
                       .chatsRunning)
        var finished = agent
        finished.status = .done
        XCTAssertNil(KeepAwake.reason(Config(), paired: true, onAC: false, snapshot: snapshot(.idle, work: LiveWork(agents: [finished]))))
    }

    func testNeedsAPairedPhone() {
        var cfg = Config()
        cfg.keepAwakeWhenPaired = true
        XCTAssertNil(KeepAwake.reason(cfg, paired: false, onAC: true, snapshot: snapshot(.working)))
    }

    func testSettings() {
        var cfg = Config()
        cfg.keepAwakeWhileChatsRun = false
        XCTAssertNil(KeepAwake.reason(cfg, paired: true, onAC: true, snapshot: snapshot(.working)))
        cfg.keepAwakeWhenPaired = true
        XCTAssertEqual(KeepAwake.reason(cfg, paired: true, onAC: true, snapshot: snapshot(.idle)), .paired)
        XCTAssertNil(KeepAwake.reason(cfg, paired: true, onAC: false, snapshot: snapshot(.idle)), "AC only")
        cfg.keepAwakeOnlyOnAC = false
        XCTAssertEqual(KeepAwake.reason(cfg, paired: true, onAC: false, snapshot: nil), .paired)
    }
}
