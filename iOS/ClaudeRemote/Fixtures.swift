import Foundation
import WatchProtocol

/// Sample data for SwiftUI previews.
enum Fixtures {
    static let now = Date()

    static func profile(_ id: String, _ name: String) -> Profile {
        Profile(id: id, name: name, dataDir: URL(fileURLWithPath: "/Users/rashid/Library/Application Support/Claude-\(id)"))
    }

    static func session(_ id: String, profile: String, title: String, cwd: String, minutesAgo: Double,
                        activity: SessionStatus.Activity, last: TranscriptTail.Last = .assistantDone,
                        tasks: [TaskItem] = [], limit: RateLimitHit? = nil, work: LiveWork? = nil) -> SessionStatus {
        let at = now.addingTimeInterval(-minutesAgo * 60)
        var s = SessionStatus(
            info: SessionInfo(id: id, cliSessionId: "cli-\(id)", priorCliSessionIds: [], profileId: profile,
                              accountUuid: "acct-\(profile)", title: title, cwd: cwd, model: "claude-opus-5-6",
                              permissionMode: "default", lastActivityAt: at, isArchived: false, desktopError: nil,
                              desktopErrorAt: nil, hasPendingPermission: false, folder: "acct-\(profile)/org-1"),
            activity: activity,
            tail: TranscriptTail(last: last, lastAt: at, lastRateLimit: limit, lastSuccessAt: at),
            tasks: tasks, tokens5h: 120_000, tokens7d: 2_400_000, work: work)
        s.info.effort = "high"; s.info.canSetModel = true
        s.info.actions = ChatActions.supported(s.info).map(\.rawValue)   // swipe left shows what it supports
        return s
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

    /// Three things waiting in one chat, a recap and a closed chat (`-demoState asks`).
    static var asksSnapshot: Snapshot {
        var s = snapshot
        func ask(_ id: String, _ ago: Double, _ summary: String, _ qs: [PromptQuestion]? = nil) -> PendingPrompt {
            PendingPrompt(id: id, chatId: "local_a2", profileId: "default", chatTitle: "Fix DNS for mail",
                          toolName: qs == nil ? "Bash" : "AskUserQuestion", summary: summary, source: .headless,
                          kind: qs == nil ? .permission : .question, at: now.addingTimeInterval(-ago), viewOnly: false, questions: qs)
        }
        s.prompts = [
            ask("a1", 60, "Which database should I use?", [
                PromptQuestion(question: "Which database should I use?", header: "Database",
                               options: [.init(label: "Postgres", description: "Relational, robust"), .init(label: "SQLite", description: "One file")]),
                PromptQuestion(question: "How should people sign in?", header: "Auth",
                               options: [.init(label: "Email link", description: "No passwords"), .init(label: "Passkey", description: "Face ID")])]),
            ask("a2", 30, "dig +short MX lajward.dev"), ask("a3", 10, "swift test"),
        ]
        for a in s.accounts.indices {
            for i in s.accounts[a].sessions.indices where ["local_b2", "local_c1"].contains(s.accounts[a].sessions[i].id) {
                s.accounts[a].sessions[i].info.isTerminal = true
                s.accounts[a].sessions[i].info.openInTerminal = s.accounts[a].sessions[i].id == "local_b2" ? true : nil
                s.accounts[a].sessions[i].info.recap = "The forecaster is split in two and its tests pass. Next, say whether the old one can be deleted."
            }
        }
        return s
    }

    static let sessions: [String: [SessionStatus]] = [
        "default": [
            session("local_a1", profile: "default", title: "Mobile remote bridge", cwd: "/Users/rashid/Development/claude-watch",
                    minutesAgo: 1, activity: .working, last: .assistantTool,
                    tasks: [TaskItem(id: "1", subject: "Write server", status: .completed),
                            TaskItem(id: "2", subject: "Run tests", activeForm: "Running swift test", status: .in_progress),
                            TaskItem(id: "3", subject: "Update docs", status: .pending)],
                    work: work.brief),
            session("local_a2", profile: "default", title: "Fix DNS for mail", cwd: "/Users/rashid/Development/infra",
                    minutesAgo: 4, activity: .waiting, last: .assistantTool),
        ],
        "account-1": [
            session("local_b1", profile: "account-1", title: "HMIS demo seed data", cwd: "/Users/rashid/Development/hmis",
                    minutesAgo: 22, activity: .failed, last: .rateLimited,
                    limit: RateLimitHit(at: now.addingTimeInterval(-1300), resetsAt: now.addingTimeInterval(3600),
                                        kind: .fiveHour, text: "5-hour limit reached")),
            session("local_b2", profile: "account-1", title: "Refactor forecaster", cwd: "/Users/rashid/Development/claude-watch",
                    minutesAgo: 180, activity: .idle),
        ],
        "account-2": [
            session("local_c1", profile: "account-2", title: "Landing page copy", cwd: "/Users/rashid/Sites/lajward",
                    minutesAgo: 60 * 26, activity: .idle),
        ],
    ]

    static func account(_ id: String, _ name: String, state: AccountState, five: Double, week: Double,
                        mode: RetryMode = .ui) -> AccountStatus {
        AccountStatus(profile: profile(id, name), memberProfileIds: [id], alsoOpenIn: [], accountUuid: "acct-\(id)",
                      running: state != .offline, pid: 123, state: state,
                      limitedUntil: state == .limited ? now.addingTimeInterval(3600) : nil,
                      limitKind: state == .limited ? .fiveHour : nil,
                      fiveHour: LimitForecast(percent: five, samplePercent: five, sampleAt: now, ratePerHour: 12,
                                              hitsAt: five > 60 && five < 100 ? now.addingTimeInterval(2900) : nil,
                                              resetsAt: now.addingTimeInterval(state == .limited ? 3600 : 7200),
                                              resetsFirst: five < 60),
                      weekly: LimitForecast(percent: week, samplePercent: week, sampleAt: now, ratePerHour: 0.8,
                                            resetsAt: now.addingTimeInterval(3 * 86400), resetsFirst: true),
                      tokens5h: 900_000, tokens7d: 12_000_000, tokensPerHourNow: 140_000,
                      sessions: sessions[id] ?? [], retryMode: mode)
    }

    static let locations: [ChatLocation] = [
        ChatLocation(profileId: "default", accountUuid: "acct-default", orgUuid: "org-1", profileName: "Personal",
                     label: "Personal · Lajward", chatCount: 42),
        ChatLocation(profileId: "account-1", accountUuid: "acct-account-1", orgUuid: "org-1", profileName: "Work",
                     label: "Work · Hamagan", chatCount: 17),
        ChatLocation(profileId: "account-2", accountUuid: "acct-account-2", orgUuid: "org-1", profileName: "Spare",
                     label: "Spare · Personal", chatCount: 3),
    ]

    static let snapshot = Snapshot(
        at: now,
        accounts: [account("default", "Personal", state: .working, five: 64, week: 38),
                   account("account-1", "Work", state: .limited, five: 100, week: 71, mode: .cli),
                   account("account-2", "Spare", state: .free, five: 8, week: 12, mode: .off)],
        queue: [RetryItem(sessionId: "local_b1", cliSessionId: "cli-local_b1", profileId: "account-1",
                          title: "HMIS demo seed data", cwd: "/Users/rashid/Development/hmis",
                          failedAt: now.addingTimeInterval(-1300), resetsAt: now.addingTimeInterval(3600),
                          status: .waiting, attempts: 0, lastAttemptAt: nil, lastMode: nil, note: nil)],
        engineOwner: true, scanning: false,
        moves: [PendingMove(id: "mv1", sessionId: "local_b2", title: "Refactor forecaster", from: locations[1],
                            to: locations[0], createdAt: now.addingTimeInterval(-600), status: .pending,
                            note: "Waiting for the windows to restart"),
                PendingMove(id: "mv0", sessionId: "local_c1", title: "Landing page copy", from: locations[0],
                            to: locations[2], createdAt: now.addingTimeInterval(-86400), status: .done,
                            finishedAt: now.addingTimeInterval(-86000))],
        locations: locations,
        profiles: [profile("default", "Personal"), profile("account-1", "Work"), profile("account-2", "Spare")],
        prompts: [PendingPrompt(id: "p1", chatId: "local_a2", profileId: "default", chatTitle: "Fix DNS for mail",
                                toolName: "Bash", summary: "dig +short MX lajward.dev",
                                detail: "dig +short MX lajward.dev && dig +short TXT _dmarc.lajward.dev",
                                source: .desktop, kind: .permission, at: now.addingTimeInterval(-200),
                                canAllowAlways: true)],
        replies: [QueuedReply(id: "q1", chatId: "local_a2", text: "also check the DKIM record",
                              at: now.addingTimeInterval(-30))],
        newChat: NewChatSupport(cliFound: true, cliDirs: [
            CLIDir(id: "terminal", name: "Terminal", accountUuid: "acct-default", email: "me@example.com"),
            CLIDir(id: "terminal:claude-1", name: "Terminal (claude-1)", accountUuid: "acct-account-1", email: "work@example.com"),
            CLIDir(id: "terminal:claude-3", name: "Terminal (claude-3)"),
        ], terminalApp: .iterm2, runCommandAllowed: true, attachmentMaxBytes: NewChatAttachments.maxBytes,
           replyAttachments: true, models: ModelCatalog.models, efforts: ModelCatalog.efforts))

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
            let cwd: String = long ? "/Users/rashid/Development/an-extremely-long-project-folder-name"
                : "/Users/rashid/Development/misc"
            extra.append(session("local_x\(i)", profile: "account-2", title: title, cwd: cwd,
                                 minutesAgo: Double(i) * 300, activity: .idle))
        }
        if let i = s.accounts.firstIndex(where: { $0.id == "account-2" }) { s.accounts[i].sessions += extra }
        return s
    }

    static let messages: [ChatMessage] = [
        ChatMessage(id: "m1", kind: .user, at: now.addingTimeInterval(-600), text: "Why is mail bouncing for **lajward.dev**?"),
        ChatMessage(id: "m2", kind: .assistant, at: now.addingTimeInterval(-590),
                    text: "Let me check the `MX` and SPF records first.\n\nI'll start with DNS."),
        ChatMessage(id: "m3", kind: .tool, at: now.addingTimeInterval(-580), text: "Ran dig +short MX lajward.dev",
                    toolName: "Bash", toolOK: true),
        ChatMessage(id: "m4", kind: .tool, at: now.addingTimeInterval(-570), text: "Read main.cf",
                    toolName: "Read", toolOK: false, path: "/etc/postfix/main.cf"),
        ChatMessage(id: "m5", kind: .tool, at: now.addingTimeInterval(-560), text: "Searched relayhost",
                    toolName: "Grep", toolOK: nil),
        ChatMessage(id: "m6", kind: .error, at: now.addingTimeInterval(-550), text: "API Error: overloaded"),
        ChatMessage(id: "m7", kind: .assistant, at: now.addingTimeInterval(-540), text: markdownReply),
        ChatMessage(id: "m8", kind: .tool, at: now.addingTimeInterval(-530), text: "Wrote relay.md", toolName: "Write", toolOK: true,
                    path: "/Users/rashid/Development/infra/docs/relay.md"),
        ChatMessage(id: "m9", kind: .assistant, at: now.addingTimeInterval(-520), text: """
        Written up in `docs/relay.md`, with the check in scripts/check.sh:12. The report is /tmp/relay/report.html, all in `docs/`.

        ```
        wrote ~/Reports/relay.pdf
        ```
        """),
    ]

    static let markdownReply = """
    ## Found it

    Mail bounces because **SPF** doesn't list the relay. Two fixes:

    1. Add the relay to the `TXT` record
    2. Re-check with `dig` once DNS updates
    - [x] MX records point at the mail host
    - [ ] SPF includes the relay

    ```sh
    $ dig +short TXT lajward.dev
    "v=spf1 include:relay.example.net -all" # after the fix
    ```

    > DNS can take up to an hour to update.

    | record | now | needed |
    |---|---|---|
    | MX | ok | ok |
    | SPF | missing relay | `include:relay` |
    """

    static let folders: [FolderSuggestion] = [
        FolderSuggestion(cwd: "/Users/rashid/Development/claude-watch", lastUsedAt: now.addingTimeInterval(-300), trusted: true),
        FolderSuggestion(cwd: "/Users/rashid/Development/infra", lastUsedAt: now.addingTimeInterval(-7200), trusted: true),
        FolderSuggestion(cwd: "/Users/rashid/Sites/lajward", lastUsedAt: now.addingTimeInterval(-90000), trusted: false),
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
                            apps: [app("claude:900", "Claude · Personal", 6.4, 140, 41),
                                   app("/Applications/Docker.app", "Docker", 6.1, 22, 10),
                                   app("pid:4411", "qemu-system-aarch64", 1.9, 85, 1, quit: false),
                                   app("/Applications/Google Chrome.app", "Google Chrome", 1.6, 9, 18),
                                   app("pid:5120", "python3", 0.9, 98, 1, quit: false)],
                            cleanable: [CleanTarget(id: "derivedData", label: "Xcode DerivedData", bytes: 14_200_000_000),
                                        CleanTarget(id: "npm", label: "npm cache", bytes: 2_100_000_000),
                                        CleanTarget(id: "trash", label: "Trash", bytes: 3_400_000_000)],
                            history: history,
                            auto: AutoActSummary(enabled: false, afterSeconds: 120, quitApps: ["/Applications/Docker.app"],
                                                 closeIdleClaude: true, cleanTargets: []))
    }()
}

// MARK: - Long chats (demo `-demoLong <n>`): scrolling, paging and speed

extension Fixtures {
    /// A transcript of `count` messages in the shape of a long working session: questions, runs of tool calls,
    /// short answers, and now and then a very long reply (a long explanation, a big code block, a huge log).
    static func longChat(count: Int) -> [ChatMessage] {
        var out: [ChatMessage] = []
        out.reserveCapacity(count)
        let start = now.addingTimeInterval(-Double(count) * 20)
        var i = 0
        func add(_ kind: ChatMessage.Kind, _ text: String, tool: String? = nil, ok: Bool? = nil) {
            guard out.count < count else { return }
            out.append(ChatMessage(id: "long-\(out.count)", kind: kind, at: start.addingTimeInterval(Double(out.count) * 20),
                                   text: text, toolName: tool, toolOK: ok))
        }
        while out.count < count {
            add(.user, "step \(i): check the \(["relay", "SPF record", "bounce log", "DKIM key", "queue"][i % 5]) and fix what's wrong")
            for t in 0..<(i % 4 + 1) {
                add(.tool, ["Read Sources/Mail/Relay.swift", "Bash dig +short TXT lajward.dev", "Grep relayhost",
                            "Edit main.cf"][t % 4], tool: ["Read", "Bash", "Grep", "Edit"][t % 4], ok: t % 7 != 6)
            }
            switch i % 12 {
            case 5: add(.assistant, longReply(paragraphs: 60, seed: i))           // ~25k characters
            case 11: add(.assistant, hugeLog(lines: i % 24 == 11 ? 2500 : 600))  // a pasted log in one code block
            default: add(.assistant, i % 3 == 0 ? markdownReply : "Done: step \(i) checked. The **relay** answers and `postfix check` is clean.")
            }
            i += 1
        }
        return out
    }

    static func longReply(paragraphs: Int, seed: Int) -> String {
        var s = "## Long answer \(seed)\n\n"
        for p in 0..<paragraphs {
            switch p % 6 {
            case 2: s += "```swift\n" + (0..<14).map { "let value\($0) = relay.check(\"lajward.dev\", attempt: \($0)) // retry \(p)" }.joined(separator: "\n") + "\n```\n\n"
            case 4: s += (0..<5).map { "- item \($0) of paragraph \(p): the **record** must list `include:relay.example.net`" }.joined(separator: "\n") + "\n\n"
            default:
                s += "Paragraph \(p). Mail bounces because SPF doesn't list the relay, so receiving servers treat the message as "
                    + "spoofed and reject it with a 550. Adding the relay to the `TXT` record fixes it once DNS updates, which can "
                    + "take up to an hour. Until then the queue keeps retrying every few minutes; nothing is lost.\n\n"
            }
        }
        return s
    }

    static func hugeLog(lines: Int) -> String {
        "Here is the full log:\n\n```log\n"
            + (0..<lines).map { "2026-12-09 10:\(String(format: "%02d", $0 % 60)):\(String(format: "%02d", ($0 * 7) % 60)) postfix/smtp[\(4000 + $0)]: 9F1C2\($0): to=<user\($0)@example.com>, relay=mx.example.com[203.0.113.\($0 % 255)]:25, status=deferred" }.joined(separator: "\n")
            + "\n```\n\nThat's every attempt since this morning."
    }
}
