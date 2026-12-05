import Foundation
import WatchProtocol

/// Sample data for SwiftUI previews.
enum Fixtures {
    static let now = Date()

    static func profile(_ id: String, _ name: String) -> Profile {
        Profile(id: id, name: name, dataDir: URL(fileURLWithPath: "/Users/demo/Library/Application Support/Claude-\(id)"))
    }

    static func session(_ id: String, profile: String, title: String, cwd: String, minutesAgo: Double,
                        activity: SessionStatus.Activity, last: TranscriptTail.Last = .assistantDone,
                        tasks: [TaskItem] = [], limit: RateLimitHit? = nil, work: LiveWork? = nil) -> SessionStatus {
        let at = now.addingTimeInterval(-minutesAgo * 60)
        return SessionStatus(
            info: SessionInfo(id: id, cliSessionId: "cli-\(id)", priorCliSessionIds: [], profileId: profile,
                              accountUuid: "acct-\(profile)", title: title, cwd: cwd, model: "claude-opus",
                              permissionMode: "default", lastActivityAt: at, isArchived: false, desktopError: nil,
                              desktopErrorAt: nil, hasPendingPermission: false, folder: "acct-\(profile)/org-1"),
            activity: activity,
            tail: TranscriptTail(last: last, lastAt: at, lastRateLimit: limit, lastSuccessAt: at),
            tasks: tasks, tokens5h: 120_000, tokens7d: 2_400_000, work: work)
    }

    /// A busy chat as the open-chat panel sees it: a command running, subagents and background tasks.
    static let work = LiveWork(
        running: [RunningTool(id: "t1", name: "Bash", summary: "Bash: swift test --parallel",
                              startedAt: now.addingTimeInterval(-42))],
        agents: [
            AgentRun(id: "a1", description: "Survey the transcript parser", type: "Explore",
                     step: "Searched “isSidechain”", steps: 14, startedAt: now.addingTimeInterval(-185)),
            AgentRun(id: "a2", description: "Write the relay docs", type: "general-purpose", background: true,
                     step: "Edited docs/RELAY.md", steps: 6, startedAt: now.addingTimeInterval(-95)),
            AgentRun(id: "a3", description: "Check the Live Activity widget", type: "Explore", status: .done,
                     steps: 9, startedAt: now.addingTimeInterval(-400), endedAt: now.addingTimeInterval(-250)),
        ],
        shells: [
            BackgroundShell(id: "b1", summary: "Start the relay dev server", startedAt: now.addingTimeInterval(-610)),
            BackgroundShell(id: "b2", kind: .monitor, summary: "watch the TestFlight upload",
                            startedAt: now.addingTimeInterval(-300)),
        ])

    static let home = "/Users/demo/Projects/"

    /// The next 4:00 on the clock, at least 20 minutes away: when Acme's 5-hour window resets.
    static let acmeReset: Date = {
        let cal = Calendar.current
        var d = cal.nextDate(after: now.addingTimeInterval(20 * 60), matching: DateComponents(minute: 0),
                             matchingPolicy: .nextTime) ?? now.addingTimeInterval(3600)
        while cal.component(.hour, from: d) % 12 != 4 { d = d.addingTimeInterval(3600) }
        return d
    }()

    static func limitHit(_ minutesAgo: Double) -> RateLimitHit {
        RateLimitHit(at: now.addingTimeInterval(-minutesAgo * 60), resetsAt: acmeReset, kind: .fiveHour,
                     text: "5-hour limit reached")
    }

    // Made-up accounts and chats (the same as the Mac app's SW_DEMO data): safe for screenshots.
    static let sessions: [String: [SessionStatus]] = [
        "default": [
            session("local_a1", profile: "default", title: "Write the release notes", cwd: home + "session-site",
                    minutesAgo: 25, activity: .idle),
            session("local_a2", profile: "default", title: "Tidy the website copy", cwd: home + "session-site",
                    minutesAgo: 190, activity: .idle),
        ],
        "account-1": [
            session("local_b1", profile: "account-1", title: "Refactor the billing worker", cwd: home + "billing-worker",
                    minutesAgo: 22, activity: .failed, last: .rateLimited, limit: limitHit(22)),
            session("local_b2", profile: "account-1", title: "Migrate the D1 schema", cwd: home + "billing-worker",
                    minutesAgo: 18, activity: .failed, last: .rateLimited, limit: limitHit(18)),
            session("local_b3", profile: "account-1", title: "Fix flaky invoice tests", cwd: home + "invoices",
                    minutesAgo: 12, activity: .failed, last: .rateLimited, limit: limitHit(12)),
            session("local_b4", profile: "account-1", title: "Add Stripe webhooks", cwd: home + "billing-worker",
                    minutesAgo: 300, activity: .idle),
        ],
        "account-2": [
            session("local_c1", profile: "account-2", title: "iOS pairing flow", cwd: home + "remote-ios",
                    minutesAgo: 1, activity: .working, last: .assistantTool,
                    tasks: [TaskItem(id: "1", subject: "Scan the QR code", status: .completed),
                            TaskItem(id: "2", subject: "Store the device key", status: .completed),
                            TaskItem(id: "3", subject: "Run the tests", activeForm: "Running swift test", status: .in_progress),
                            TaskItem(id: "4", subject: "Update the docs", status: .pending)],
                    work: work.brief),
            session("local_c2", profile: "account-2", title: "Tune the relay timeouts", cwd: home + "relay",
                    minutesAgo: 3, activity: .waiting, last: .assistantTool),
            session("local_c3", profile: "account-2", title: "Draft the launch email", cwd: home + "session-site",
                    minutesAgo: 8, activity: .idle),
        ],
    ]

    static func account(_ id: String, _ name: String, state: AccountState, five: Double, week: Double,
                        hitsIn: Double? = nil, mode: RetryMode = .ui) -> AccountStatus {
        let reset = state == .limited ? acmeReset : now.addingTimeInterval(hitsIn == nil ? 10200 : 5700)
        return AccountStatus(profile: profile(id, name), memberProfileIds: [id], alsoOpenIn: [], accountUuid: "acct-\(id)",
                      running: state != .offline, pid: 123, state: state,
                      limitedUntil: state == .limited ? acmeReset : nil,
                      limitKind: state == .limited ? .fiveHour : nil,
                      fiveHour: LimitForecast(percent: five, samplePercent: five, sampleAt: now, ratePerHour: hitsIn == nil ? 4 : 26,
                                              hitsAt: hitsIn.map { now.addingTimeInterval($0 * 60) },
                                              resetsAt: reset, resetsFirst: hitsIn == nil && five < 100),
                      weekly: LimitForecast(percent: week, samplePercent: week, sampleAt: now, ratePerHour: 0.6,
                                            resetsAt: now.addingTimeInterval(3 * 86400), resetsFirst: true),
                      tokens5h: 900_000, tokens7d: 12_000_000, tokensPerHourNow: state == .working ? 1_900_000 : 0,
                      sessions: sessions[id] ?? [], retryMode: mode)
    }

    static let locations: [ChatLocation] = [
        ChatLocation(profileId: "default", accountUuid: "acct-default", orgUuid: "org-1", profileName: "Personal",
                     label: "Personal · Individual", chatCount: 6),
        ChatLocation(profileId: "account-1", accountUuid: "acct-account-1", orgUuid: "org-1", profileName: "Acme",
                     label: "Acme · Acme Inc", chatCount: 8),
        ChatLocation(profileId: "account-2", accountUuid: "acct-account-2", orgUuid: "org-1", profileName: "Labs",
                     label: "Labs · Labs Team", chatCount: 6),
    ]

    static func retry(_ id: String, _ profile: String, _ title: String, _ folder: String, failedAgo: Double,
                      _ status: RetryItem.Status, resets: Date?, attempts: Int = 0, note: String? = nil) -> RetryItem {
        RetryItem(sessionId: id, cliSessionId: "cli-\(id)", profileId: profile, title: title, cwd: home + folder,
                  failedAt: now.addingTimeInterval(-failedAgo * 60), resetsAt: resets, status: status, attempts: attempts,
                  lastAttemptAt: attempts > 0 ? now.addingTimeInterval(-40) : nil, lastMode: attempts > 0 ? .cli : nil,
                  note: note)
    }

    static let snapshot = Snapshot(
        at: now,
        accounts: [account("default", "Personal", state: .free, five: 38, week: 22),
                   account("account-1", "Acme", state: .limited, five: 100, week: 64, mode: .cli),
                   account("account-2", "Labs", state: .working, five: 81, week: 47, hitsIn: 42.5)],
        queue: [retry("local_b1", "account-1", "Refactor the billing worker", "billing-worker", failedAgo: 22, .waiting, resets: acmeReset),
                retry("local_b2", "account-1", "Migrate the D1 schema", "billing-worker", failedAgo: 18, .waiting, resets: acmeReset),
                retry("local_b3", "account-1", "Fix flaky invoice tests", "invoices", failedAgo: 12, .waiting, resets: acmeReset),
                retry("local_a1", "default", "Write the release notes", "session-site", failedAgo: 400, .done,
                      resets: now.addingTimeInterval(-7200), attempts: 1, note: "resumed · replied in 14s")],
        engineOwner: true, scanning: false,
        moves: [PendingMove(id: "mv1", sessionId: "local_a2", title: "Tidy the website copy", from: locations[0],
                            to: locations[2], createdAt: now.addingTimeInterval(-600), status: .pending,
                            note: "Waiting for the windows to restart"),
                PendingMove(id: "mv0", sessionId: "local_b4", title: "Add Stripe webhooks", from: locations[2],
                            to: locations[1], createdAt: now.addingTimeInterval(-7200), status: .done,
                            finishedAt: now.addingTimeInterval(-7000))],
        locations: locations,
        profiles: [profile("default", "Personal"), profile("account-1", "Acme"), profile("account-2", "Labs")],
        prompts: [PendingPrompt(id: "p1", chatId: "local_c2", profileId: "account-2", chatTitle: "Tune the relay timeouts",
                                toolName: "Bash", summary: "npx wrangler deploy --env staging",
                                detail: "npx wrangler deploy --env staging && curl -s https://staging.example.com/health",
                                source: .desktop, kind: .permission, at: now.addingTimeInterval(-180),
                                canAllowAlways: true)],
        replies: [QueuedReply(id: "q1", chatId: "local_c2", text: "then run the soak test again",
                              at: now.addingTimeInterval(-30))])

    /// Accounts but no chats, prompts, retries or moves: for the empty states.
    static var emptySnapshot: Snapshot {
        var s = snapshot
        for i in s.accounts.indices { s.accounts[i].sessions = [] }
        s.prompts = []
        s.queue = []
        s.moves = []
        return s
    }

    /// More chats than fit on a screen, with long titles: for scrolling clear of the dock and truncation.
    static var busySnapshot: Snapshot {
        var s = snapshot
        var extra: [SessionStatus] = []
        for i in 1...9 {
            let long = i == 1
            let title: String = long ? "A really long chat title that will not fit on one line of a phone" : "Older chat \(i)"
            let cwd: String = long ? home + "an-extremely-long-project-folder-name" : home + "misc"
            extra.append(session("local_x\(i)", profile: "account-2", title: title, cwd: cwd,
                                 minutesAgo: Double(i) * 300, activity: .idle))
        }
        if let i = s.accounts.firstIndex(where: { $0.id == "account-2" }) { s.accounts[i].sessions += extra }
        return s
    }

    static let messages: [ChatMessage] = [
        ChatMessage(id: "m1", kind: .user, at: now.addingTimeInterval(-600),
                    text: "Pairing over the **relay** drops after a minute on the phone. Find out why and fix it."),
        ChatMessage(id: "m2", kind: .assistant, at: now.addingTimeInterval(-590),
                    text: "Let me check the relay's `keepAlive` and the client's idle timeout first.\n\nI'll start with the room code."),
        ChatMessage(id: "m3", kind: .tool, at: now.addingTimeInterval(-580), text: "Searched keepAlive",
                    toolName: "Grep", toolOK: true),
        ChatMessage(id: "m4", kind: .tool, at: now.addingTimeInterval(-570), text: "Read relay/src/room.ts",
                    toolName: "Read", toolOK: true),
        ChatMessage(id: "m5", kind: .assistant, at: now.addingTimeInterval(-560),
                    text: "Found it: the room closes idle sockets after **60 s**, but the phone only pings every 90 s. I'll ping every 25 s and redeploy to staging."),
        ChatMessage(id: "m6", kind: .tool, at: now.addingTimeInterval(-550), text: "Edited relay/src/room.ts",
                    toolName: "Edit", toolOK: true),
    ]

    static let folders: [FolderSuggestion] = [
        FolderSuggestion(cwd: home + "remote-ios", lastUsedAt: now.addingTimeInterval(-300), trusted: true),
        FolderSuggestion(cwd: home + "billing-worker", lastUsedAt: now.addingTimeInterval(-7200), trusted: true),
        FolderSuggestion(cwd: home + "session-site", lastUsedAt: now.addingTimeInterval(-90000), trusted: false),
    ]

    static let usage: [UsageSample] = (0..<48).map { i in
        let t = now.addingTimeInterval(Double(i - 48) * 900)
        return UsageSample(t: t, org: "org-1", fiveHour: Double((i * 7) % 100), weekly: 20 + Double(i) * 0.4)
    }

    static let system: SystemHealth = {
        let GB: Int64 = 1_000_000_000
        func app(_ id: String, _ name: String, _ gb: Double, _ cpu: Double, _ n: Int, quit: Bool = true) -> AppUsage {
            AppUsage(id: id, name: name, rss: Int64(gb * 1e9), cpu: cpu, processes: n, pids: [4000 + Int32(n)],
                     mainPid: 4000 + Int32(n), canQuit: quit, canKill: true)
        }
        let history = (0..<120).map { i -> HealthPoint in
            let x = Double(i) / 12
            return HealthPoint(at: now.addingTimeInterval(Double(i - 120) * 5), memUsed: Int64((19 + 2 * sin(x)) * 1e9),
                               swapUsed: Int64((6.5 + Double(i) / 80) * 1e9), diskFree: 118 * GB - Int64(i) * 20_000_000,
                               load1: 9 + 4 * sin(x * 1.7))
        }
        return SystemHealth(at: now, level: .warn, reasons: ["swap 8.0/10 GB"], pressure: .ok,
                            memTotal: 26 * GB, memUsed: 21 * GB, memCompressed: 4 * GB, swapUsed: 8 * GB, swapTotal: 10 * GB,
                            diskFree: 118 * GB, diskTotal: 995 * GB, load1: 11.2, load5: 10.4, cores: 10, thermal: "nominal",
                            apps: [app("claude:900", "Claude · Labs", 6.4, 140, 41),
                                   app("/Applications/Docker.app", "Docker", 6.1, 22, 10),
                                   app("/Applications/Xcode.app", "Xcode", 3.9, 35, 6),
                                   app("/Applications/Google Chrome.app", "Google Chrome", 1.6, 9, 18),
                                   app("pid:5120", "node", 0.9, 98, 1, quit: false)],
                            cleanable: [CleanTarget(id: "derivedData", label: "Xcode DerivedData", bytes: 14_200_000_000),
                                        CleanTarget(id: "npm", label: "npm cache", bytes: 2_100_000_000),
                                        CleanTarget(id: "trash", label: "Trash", bytes: 3_400_000_000)],
                            history: history,
                            auto: AutoActSummary(enabled: false, afterSeconds: 120, quitApps: ["/Applications/Docker.app"],
                                                 closeIdleClaude: true, cleanTargets: []))
    }()
}
