#if DEBUG
import Foundation
import WatchCore

/// Debug builds only: `SW_DEMO=1` shows this fixed, made-up data instead of the Mac's real chats, for
/// marketing screenshots. Nothing is read from Claude's folders and nothing is written: the model skips
/// the monitor, the system sampler and the bridge, and every action (retry, move, quit, config) is a
/// no-op (see `WatchModel.demo`). Mirrors the iPhone app's `Fixtures.swift`.
enum DemoData {
    static let now = Date()
    static let home = "/Users/demo/Projects/"

    /// The next 4:00 on the clock, at least 20 minutes away: when Acme's 5-hour window resets.
    static let acmeReset: Date = {
        let cal = Calendar.current
        var d = cal.nextDate(after: now.addingTimeInterval(20 * 60), matching: DateComponents(minute: 0),
                             matchingPolicy: .nextTime) ?? now.addingTimeInterval(3600)
        while cal.component(.hour, from: d) % 12 != 4 { d = d.addingTimeInterval(3600) }
        return d
    }()

    static func profile(_ id: String, _ name: String) -> Profile {
        Profile(id: id, name: name, dataDir: URL(fileURLWithPath: "/Users/demo/Library/Application Support/Claude-\(name)"))
    }

    static let profiles = [profile("default", "Personal"), profile("account-1", "Acme"), profile("account-2", "Labs")]

    static let locations: [ChatLocation] = [
        ChatLocation(profileId: "default", accountUuid: "acct-default", orgUuid: "org-1", profileName: "Personal",
                     label: "Personal · Individual", chatCount: 6),
        ChatLocation(profileId: "account-1", accountUuid: "acct-account-1", orgUuid: "org-1", profileName: "Acme",
                     label: "Acme · Acme Inc", chatCount: 8),
        ChatLocation(profileId: "account-2", accountUuid: "acct-account-2", orgUuid: "org-1", profileName: "Labs",
                     label: "Labs · Labs Team", chatCount: 6),
    ]

    static func session(_ id: String, _ profile: String, _ title: String, _ folder: String, minutesAgo: Double,
                        _ activity: SessionStatus.Activity, last: TranscriptTail.Last = .assistantDone,
                        tasks: [TaskItem] = [], limit: RateLimitHit? = nil, work: LiveWork? = nil,
                        tokens: Double = 120_000) -> SessionStatus {
        let at = now.addingTimeInterval(-minutesAgo * 60)
        return SessionStatus(
            info: SessionInfo(id: id, cliSessionId: "cli-\(id)", priorCliSessionIds: [], profileId: profile,
                              accountUuid: "acct-\(profile)", title: title, cwd: home + folder, model: "claude-opus",
                              permissionMode: "default", lastActivityAt: at, isArchived: false, desktopError: nil,
                              desktopErrorAt: nil, hasPendingPermission: false, folder: "acct-\(profile)/org-1"),
            activity: activity,
            tail: TranscriptTail(last: last, lastAt: at, lastRateLimit: limit, lastSuccessAt: at),
            tasks: tasks, tokens5h: tokens, tokens7d: tokens * 14, work: work)
    }

    static func limitHit(_ minutesAgo: Double) -> RateLimitHit {
        RateLimitHit(at: now.addingTimeInterval(-minutesAgo * 60), resetsAt: acmeReset, kind: .fiveHour,
                     text: "5-hour limit reached ∙ resets " + Fmt.time(acmeReset, now: now))
    }

    static let work = LiveWork(
        running: [RunningTool(id: "t1", name: "Bash", summary: "Bash: swift test --parallel",
                              startedAt: now.addingTimeInterval(-42))],
        agents: [AgentRun(id: "a1", description: "Survey the pairing code", type: "Explore",
                          step: "Searched “PairingGate”", steps: 14, startedAt: now.addingTimeInterval(-185))],
        shells: [BackgroundShell(id: "b1", summary: "Start the relay dev server", startedAt: now.addingTimeInterval(-610))])

    static let sessions: [String: [SessionStatus]] = [
        "default": [
            session("local_a1", "default", "Write the release notes", "session-site", minutesAgo: 25, .idle),
            session("local_a2", "default", "Tidy the website copy", "session-site", minutesAgo: 190, .idle),
        ],
        "account-1": [
            session("local_b1", "account-1", "Refactor the billing worker", "billing-worker", minutesAgo: 22, .failed,
                    last: .rateLimited, limit: limitHit(22), tokens: 410_000),
            session("local_b2", "account-1", "Migrate the D1 schema", "billing-worker", minutesAgo: 18, .failed,
                    last: .rateLimited, limit: limitHit(18), tokens: 260_000),
            session("local_b3", "account-1", "Fix flaky invoice tests", "invoices", minutesAgo: 12, .failed,
                    last: .rateLimited, limit: limitHit(12), tokens: 180_000),
            session("local_b4", "account-1", "Add Stripe webhooks", "billing-worker", minutesAgo: 300, .idle),
        ],
        "account-2": [
            session("local_c1", "account-2", "iOS pairing flow", "remote-ios", minutesAgo: 1, .working,
                    last: .assistantTool,
                    tasks: [TaskItem(id: "1", subject: "Scan the QR code", status: .completed),
                            TaskItem(id: "2", subject: "Store the device key", status: .completed),
                            TaskItem(id: "3", subject: "Run the tests", activeForm: "Running swift test", status: .in_progress),
                            TaskItem(id: "4", subject: "Update the docs", status: .pending)],
                    work: work, tokens: 520_000),
            session("local_c2", "account-2", "Tune the relay timeouts", "relay", minutesAgo: 3, .waiting,
                    last: .assistantTool, tokens: 230_000),
            session("local_c3", "account-2", "Draft the launch email", "session-site", minutesAgo: 8, .idle),
        ],
    ]

    static func account(_ id: String, state: AccountState, five: Double, week: Double, rate: Double,
                        hitsIn: Double? = nil, resetsIn: Double, mode: RetryMode, tokens5h: Double, pace: Double) -> AccountStatus {
        let reset = state == .limited ? acmeReset : now.addingTimeInterval(resetsIn * 60)
        return AccountStatus(
            profile: profiles.first { $0.id == id }!, memberProfileIds: [id], alsoOpenIn: [], accountUuid: "acct-\(id)",
            running: true, pid: 4000, state: state,
            limitedUntil: state == .limited ? acmeReset : nil, limitKind: state == .limited ? .fiveHour : nil,
            fiveHour: LimitForecast(percent: five, samplePercent: five, sampleAt: now, ratePerHour: rate,
                                    hitsAt: hitsIn.map { now.addingTimeInterval($0 * 60) }, resetsAt: reset,
                                    resetsFirst: hitsIn == nil && five < 100),
            weekly: LimitForecast(percent: week, samplePercent: week, sampleAt: now, ratePerHour: 0.6,
                                  resetsAt: now.addingTimeInterval(3 * 86400 + 5 * 3600), resetsFirst: true),
            tokens5h: tokens5h, tokens7d: tokens5h * 9, tokensPerHourNow: pace,
            sessions: sessions[id] ?? [], retryMode: mode)
    }

    static func retry(_ id: String, _ profile: String, _ title: String, _ folder: String, failedAgo: Double,
                      _ status: RetryItem.Status, resets: Date?, attempts: Int = 0, note: String? = nil) -> RetryItem {
        RetryItem(sessionId: id, cliSessionId: "cli-\(id)", profileId: profile, title: title, cwd: home + folder,
                  failedAt: now.addingTimeInterval(-failedAgo * 60), resetsAt: resets, status: status, attempts: attempts,
                  lastAttemptAt: attempts > 0 ? now.addingTimeInterval(-40) : nil, lastMode: attempts > 0 ? .cli : nil,
                  note: note)
    }

    static func snapshot() -> Snapshot {
        Snapshot(
            at: now,
            accounts: [
                account("default", state: .free, five: 38, week: 22, rate: 4, resetsIn: 170, mode: .ui,
                        tokens5h: 1_400_000, pace: 0),
                account("account-1", state: .limited, five: 100, week: 64, rate: 0, resetsIn: 0, mode: .cli,
                        tokens5h: 6_800_000, pace: 0),
                account("account-2", state: .working, five: 81, week: 47, rate: 26, hitsIn: 42.5, resetsIn: 95, mode: .ui,
                        tokens5h: 5_100_000, pace: 1_900_000),
            ],
            queue: [
                retry("local_b1", "account-1", "Refactor the billing worker", "billing-worker", failedAgo: 22, .waiting, resets: acmeReset),
                retry("local_b2", "account-1", "Migrate the D1 schema", "billing-worker", failedAgo: 18, .waiting, resets: acmeReset),
                retry("local_b3", "account-1", "Fix flaky invoice tests", "invoices", failedAgo: 12, .waiting, resets: acmeReset),
                retry("local_c3", "account-2", "Draft the launch email", "session-site", failedAgo: 95, .verifying,
                      resets: now.addingTimeInterval(-60), attempts: 1),
                retry("local_a1", "default", "Write the release notes", "session-site", failedAgo: 400, .done,
                      resets: now.addingTimeInterval(-7200), attempts: 1, note: "resumed · replied in 14s"),
                retry("local_x1", "account-2", "Bump the Swift toolchain", "remote-ios", failedAgo: 900, .failed,
                      resets: now.addingTimeInterval(-30000), attempts: 3, note: "no reply after 3 tries"),
            ],
            engineOwner: true, scanning: false,
            moves: [
                PendingMove(id: "mv2", sessionId: "local_x2", title: "Speed up the CI cache", from: locations[1],
                            to: locations[2], createdAt: now.addingTimeInterval(-86400), status: .done,
                            finishedAt: now.addingTimeInterval(-86000)),
                PendingMove(id: "mv1", sessionId: "local_b4", title: "Add Stripe webhooks", from: locations[2],
                            to: locations[1], createdAt: now.addingTimeInterval(-7200), status: .done,
                            finishedAt: now.addingTimeInterval(-7000)),
                PendingMove(id: "mv0", sessionId: "local_a2", title: "Tidy the website copy", from: locations[0],
                            to: locations[2], createdAt: now.addingTimeInterval(-600), status: .pending,
                            note: "Waiting for the windows to restart"),
            ],
            locations: locations,
            profiles: profiles,
            prompts: [PendingPrompt(id: "p1", chatId: "local_c2", profileId: "account-2", chatTitle: "Tune the relay timeouts",
                                    toolName: "Bash", summary: "npx wrangler deploy --env staging",
                                    detail: "npx wrangler deploy --env staging && curl -s https://staging.example.com/health",
                                    source: .desktop, kind: .permission, at: now.addingTimeInterval(-180),
                                    canAllowAlways: true)],
            systemLevel: .warn)
    }

    /// The All chats window's list for one window (instead of reading its chat records).
    static func chats(at loc: ChatLocation) -> [ChatRecord] {
        let titles: [(String, String, Double, Bool)] = switch loc.profileId {
        case "default": [("Write the release notes", "session-site", 25, false),
                         ("Tidy the website copy", "session-site", 190, false),
                         ("Plan the photo backup script", "scripts", 1500, false),
                         ("Compare SQLite backup tools", "scripts", 2900, false),
                         ("Sort the reading list", "notes", 5000, false),
                         ("Weekend side project ideas", "notes", 9000, true)]
        case "account-1": [("Fix flaky invoice tests", "invoices", 12, false),
                           ("Migrate the D1 schema", "billing-worker", 18, false),
                           ("Refactor the billing worker", "billing-worker", 22, false),
                           ("Add Stripe webhooks", "billing-worker", 300, false),
                           ("Review the onboarding emails", "marketing-site", 1400, false),
                           ("Speed up the CI cache", "infra", 1440, false),
                           ("Write the API docs", "billing-worker", 3000, false),
                           ("Audit the IAM roles", "infra", 7000, true)]
        default: [("iOS pairing flow", "remote-ios", 1, false),
                  ("Tune the relay timeouts", "relay", 3, false),
                  ("Draft the launch email", "session-site", 8, false),
                  ("Prototype the widget", "remote-ios", 900, false),
                  ("Bump the Swift toolchain", "remote-ios", 900, false),
                  ("Profile the scroll jank", "remote-ios", 4000, false)]
        }
        return titles.enumerated().map { i, t in
            ChatRecord(id: "local_\(loc.profileId)_\(i)", cliSessionId: nil, title: t.0, cwd: home + t.1,
                       lastActivityAt: now.addingTimeInterval(-t.2 * 60), isArchived: t.3, location: loc)
        }
    }

    static func health() -> SystemHealth {
        let GB: Int64 = 1_000_000_000
        func app(_ id: String, _ name: String, _ gb: Double, _ cpu: Double, _ n: Int, quit: Bool = true) -> AppUsage {
            AppUsage(id: id, name: name, rss: Int64(gb * 1e9), cpu: cpu, processes: n, pids: [5000 + Int32(n)],
                     mainPid: 5000 + Int32(n), canQuit: quit, canKill: true)
        }
        let history = (0..<360).map { i -> HealthPoint in
            let x = Double(i) / 24
            return HealthPoint(at: now.addingTimeInterval(Double(i - 360) * 5), memUsed: Int64((26 + 2.5 * sin(x) + Double(i) / 90) * 1e9),
                               swapUsed: Int64((5.2 + Double(i) / 130) * 1e9), diskFree: 212 * GB - Int64(i) * 15_000_000,
                               load1: 7 + 3 * sin(x * 1.7) + Double(i) / 120)
        }
        return SystemHealth(at: now, level: .warn, reasons: ["swap 8.0/10 GB"], pressure: .ok,
                            memTotal: 36 * GB, memUsed: 30 * GB, memCompressed: 5 * GB, swapUsed: 8 * GB, swapTotal: 10 * GB,
                            diskFree: 207 * GB, diskTotal: 995 * GB, load1: 9.8, load5: 9.1, cores: 12, thermal: "nominal",
                            apps: [app("claude:900", "Claude · Labs", 6.4, 140, 41),
                                   app("/Applications/Docker.app", "Docker", 5.8, 22, 10),
                                   app("/Applications/Xcode.app", "Xcode", 3.9, 35, 6),
                                   app("/Applications/Google Chrome.app", "Google Chrome", 2.2, 9, 18),
                                   app("/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app", "Simulator", 1.6, 12, 4),
                                   app("pid:5120", "node", 0.9, 98, 1, quit: false)],
                            cleanable: [CleanTarget(id: "derivedData", label: "Xcode DerivedData", bytes: 14_200_000_000),
                                        CleanTarget(id: "npm", label: "npm cache", bytes: 2_100_000_000),
                                        CleanTarget(id: "trash", label: "Trash", bytes: 3_400_000_000)],
                            history: history,
                            auto: AutoActSummary(enabled: true, afterSeconds: 120, quitApps: ["/Applications/Docker.app"],
                                                 closeIdleClaude: true, cleanTargets: []))
    }
}
#endif
