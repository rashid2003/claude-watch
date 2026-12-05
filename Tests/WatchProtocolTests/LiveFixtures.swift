import Foundation
@testable import WatchProtocol

/// A snapshot shaped like a real busy Mac (design doc 1.7: 9 accounts, 30 chats, a prompt, two moves), with field
/// sizes close to the measured ones (a chat ~0.6–1.4 KB). Deterministic; dates are whole seconds so they survive JSON.
enum LiveFixture {
    static let t0 = Date(timeIntervalSince1970: 1_796_000_000)

    static func uuid(_ n: Int, _ salt: Int = 0) -> String {
        let h = String(format: "%08x", (n &* 2_654_435_761 &+ salt &* 40503) & 0xFFFF_FFFF)
        let tail = String(format: "%012x", (n &* 97 &+ salt &* 131_071) & 0xFFFF_FFFF_FFFF)
        return "\(h)-\(String(h.prefix(4)))-4\(String(h.suffix(3)))-a\(String(tail.prefix(3)))-\(tail)"
    }

    static let titles = [
        "Fix the relay reconnect when the Mac sleeps and wakes up again",
        "Live sync protocol 5: shared types and reducer",
        "Website: new landing page with the Buddy companion",
        "Investigate why the widget shows stale usage percentages",
        "Add tests for the prompt broker timeout path",
        "Refactor Monitor polling into an event-driven change watcher",
        "Release 0.8.2 to TestFlight and notarize the Mac build",
        "Billing hooks on the pricing page",
    ]
    static let projects = ["claude-watch", "claude-watch-answer", "usystems_web", "socialhub", "rashid-personal-skills"]

    static func chat(_ n: Int, account: Int, profileId: String, accountUuid: String) -> SessionStatus {
        let at = t0.addingTimeInterval(-Double(n * 97))
        let info = SessionInfo(id: "local_\(uuid(n, 1))", cliSessionId: uuid(n, 2), priorCliSessionIds: n % 3 == 0 ? [uuid(n, 3)] : [],
                               profileId: profileId, accountUuid: accountUuid, title: titles[n % titles.count],
                               cwd: "/Users/rashid/Development/\(projects[n % projects.count])", model: "claude-opus-5-5",
                               permissionMode: n % 4 == 0 ? "acceptEdits" : "default", lastActivityAt: at, isArchived: false,
                               desktopError: nil, desktopErrorAt: nil, hasPendingPermission: n == 3,
                               recordModifiedAt: at, folder: accountUuid)
        let tasks = (0..<(n % 5)).map {
            TaskItem(id: "\($0 + 1)", subject: "Step \($0 + 1): \(titles[($0 + n) % titles.count].prefix(40))",
                     activeForm: $0 == 0 ? "Working on step \($0 + 1)" : nil, status: $0 == 0 ? .in_progress : .pending)
        }
        let work: LiveWork? = n % 4 == 1
            ? LiveWork(running: [RunningTool(id: "toolu_\(uuid(n, 7).prefix(20))", name: "Bash", summary: "Bash: swift test --filter LiveSyncTests", startedAt: at)],
                       agents: n % 8 == 1 ? [AgentRun(id: "toolu_\(uuid(n, 8).prefix(20))", description: "Search the relay code", type: "Explore", startedAt: at)] : [])
            : nil
        let activity: SessionStatus.Activity = n % 4 == 1 ? .working : n == 3 ? .waiting : .idle
        return SessionStatus(info: info, activity: activity,
                             tail: TranscriptTail(last: activity == .working ? .assistantTool : .assistantDone, lastAt: at, lastSuccessAt: at),
                             tasks: tasks, tokens5h: Double(1000 + n * 37), tokens7d: Double(20_000 + n * 411), work: work)
    }

    static func profile(_ a: Int) -> Profile {
        let id = a == 0 ? "default" : a >= 6 ? "terminal:claude-\(a - 5)" : "account-\(a)"
        return Profile(id: id, name: a == 0 ? "Claude" : "Claude \(a)",
                       dataDir: URL(fileURLWithPath: "/Users/rashid/Library/Application Support/Claude-\(a)"),
                       launcherApp: a > 0 && a < 6 ? URL(fileURLWithPath: "/Applications/Claude \(a).app") : nil)
    }

    static func location(_ a: Int) -> ChatLocation {
        ChatLocation(profileId: profile(a).id, accountUuid: uuid(a, 11), orgUuid: uuid(a, 12),
                     profileName: profile(a).name, label: "\(profile(a).name) · Personal", chatCount: 3 + a)
    }

    static func snapshot(accounts nAccounts: Int = 9, chats nChats: Int = 30) -> Snapshot {
        var next = 0
        var accounts: [AccountStatus] = []
        for a in 0..<nAccounts {
            let p = profile(a)
            let acctUuid = "\(uuid(a, 11))/\(uuid(a, 12))"
            let count = nChats / nAccounts + (a < nChats % nAccounts ? 1 : 0)
            let chats = (0..<count).map { _ -> SessionStatus in
                defer { next += 1 }
                return chat(next, account: a, profileId: p.id, accountUuid: acctUuid)
            }
            accounts.append(AccountStatus(
                profile: p, memberProfileIds: [p.id], alsoOpenIn: [], accountUuid: acctUuid, running: a % 2 == 0,
                pid: a % 2 == 0 ? Int32(4000 + a) : nil, state: a == 4 ? .limited : chats.contains { $0.activity == .working } ? .working : .free,
                limitedUntil: a == 4 ? t0.addingTimeInterval(3600) : nil, limitKind: a == 4 ? .fiveHour : nil,
                fiveHour: LimitForecast(percent: Double(10 * a), samplePercent: Double(10 * a), sampleAt: t0, ratePerHour: 4,
                                        hitsAt: t0.addingTimeInterval(7200), resetsAt: t0.addingTimeInterval(9000), resetsFirst: a % 2 == 0,
                                        source: "usage API"),
                weekly: LimitForecast(percent: Double(5 * a), samplePercent: Double(5 * a), sampleAt: t0, resetsAt: t0.addingTimeInterval(86400 * 3),
                                      resetsFirst: true, source: "usage API"),
                tokens5h: Double(5000 * a), tokens7d: Double(90_000 * a), tokensPerHourNow: Double(300 * a), sessions: chats,
                retryMode: .ui, lastActiveAt: chats.first?.info.lastActivityAt))
        }
        let firstChat = accounts.first { !$0.sessions.isEmpty }!.sessions[min(3, accounts[0].sessions.count - 1)]
        let prompt = PendingPrompt(id: "\(firstChat.id):toolu_01ABCDEFGHJKMNPQRSTV", chatId: firstChat.id, profileId: firstChat.info.profileId,
                                   chatTitle: firstChat.info.title, toolName: "Bash", summary: "swift test --filter WatchProtocolTests",
                                   detail: "cd /Users/rashid/Development/claude-watch-answer && swift test --filter WatchProtocolTests",
                                   source: .desktop, kind: .permission, at: t0, canAllowAlways: true, viewOnly: false)
        let move = { (i: Int) in
            PendingMove(id: "mv-\(i)", sessionId: "local_\(uuid(i, 1))", title: titles[i], from: location(1), to: location(2),
                        createdAt: t0, status: .pending)
        }
        return Snapshot(at: t0, accounts: accounts,
                        queue: [RetryItem(sessionId: firstChat.id, cliSessionId: firstChat.info.cliSessionId, profileId: firstChat.info.profileId,
                                          title: firstChat.info.title, cwd: firstChat.info.cwd, failedAt: t0, resetsAt: t0.addingTimeInterval(3600),
                                          status: .waiting, attempts: 0, lastAttemptAt: nil, lastMode: nil, note: nil)],
                        engineOwner: true, scanning: false, moves: [move(1), move(2)],
                        locations: (0..<nAccounts).map(location), profiles: (0..<nAccounts).map(profile),
                        prompts: [prompt], systemLevel: .ok,
                        replies: [QueuedReply(id: "r-1", chatId: firstChat.id, text: "also run the relay tests", at: t0)],
                        drafts: [firstChat.id: ChatDraft(text: "half-typed thought", source: .desktop, at: t0)],
                        hiddenAccounts: [HiddenAccount(id: "hidden/acct", name: "Old account", lastActiveAt: t0)],
                        scheduled: [ScheduledContinue(chatId: firstChat.id, profileId: firstChat.info.profileId, title: firstChat.info.title,
                                                      fireAt: t0.addingTimeInterval(3600), createdAt: t0)],
                        newChat: NewChatSupport(cliFound: true, cliDirs: (0..<4).map { CLIDir(id: $0 == 0 ? "terminal" : "terminal:claude-\($0)", name: "Terminal \($0)", accountUuid: uuid($0, 11)) }))
    }

    static func json<T: Encodable>(_ v: T) -> Data { try! WireCoder.encoder.encode(v) }
}
