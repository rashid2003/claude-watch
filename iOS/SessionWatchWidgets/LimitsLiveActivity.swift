import ActivityKit
import SwiftUI
import WatchProtocol
import WidgetKit

/// Lock Screen banner, Dynamic Island, and (macOS 26+, phone nearby) the Mac's menu bar.
///
/// Stale (no push from the Mac before its stale date) or marked disconnected by the app, it dims the numbers and
/// says when the Mac was last seen.
struct LimitsLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LimitsActivityAttributes.self) { context in
            let l = context.state.opened
            LockScreenLimits(limits: l, macName: l.mac ?? context.attributes.macName,
                             offline: context.isStale || l.disconnected)
                // A tap outside the buttons opens the first chat waiting, or the app.
                .widgetURL(l.asks?.first.map { AppLink.chat($0.chat) })
                .activityBackgroundTint(WTheme.graphite.opacity(0.92))
                .activitySystemActionForegroundColor(WTheme.clay)
        } dynamicIsland: { context in
            let l = context.state.opened
            let head = l.headline
            let offline = context.isStale || l.disconnected
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    let buddy = WidgetShare.Buddy.load()
                    if buddy.show {
                        StillBuddy(style: buddy.character, mood: LiveMood(l, offline: offline).mood)
                            .frame(width: 44, height: 44)
                            .dimmed(offline)
                    } else {
                        Text("✻").font(WTheme.mono(20)).foregroundStyle(WTheme.clay).padding(.leading, 6)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    StatusTags(limits: l, offline: offline).font(WTheme.mono(12, .semibold)).padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    LiveHeader(limits: l, macName: l.mac ?? context.attributes.macName, offline: offline, trailing: false)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 6) {
                        if !offline, let ask = l.asks?.first {
                            AskActions(ask: ask, height: 36)
                        } else {
                            AccountsBlock(accounts: l.accounts, hidden: l.hidden, tight: true).dimmed(offline)
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.top, 2)
                }
            } compactLeading: {
                HStack(spacing: 3) {
                    Text("✻").foregroundStyle(offline ? WTheme.dim : WTheme.clay)
                    if offline {
                        Text(WTheme.percent(head?.five)).foregroundStyle(WTheme.dim)
                    } else if let head, head.state == .limited {
                        Text("lim").foregroundStyle(WTheme.red)
                    } else {
                        Text(WTheme.percent(head?.five)).foregroundStyle(WTheme.level(head?.five))
                    }
                }
                .font(WTheme.mono(13, .semibold))
            } compactTrailing: {
                Group {
                    if offline {
                        Text("offline").foregroundStyle(WTheme.dim)
                    } else if let head, head.state == .limited, let until = head.limitedUntilDate, until > Date() {
                        Text(timerInterval: Date()...until, countsDown: true, showsHours: true)
                            .monospacedDigit()
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: 52)
                            .foregroundStyle(WTheme.red)
                    } else if l.prompts > 0 {
                        Text("◆\(l.prompts)").foregroundStyle(WTheme.clay)
                    } else {
                        Text("7d " + WTheme.percent(head?.week)).foregroundStyle(WTheme.dim)
                    }
                }
                .font(WTheme.mono(12, .semibold))
            } minimal: {
                Gauge(value: Double(min(100, head?.pressure ?? 0)), in: 0...100) {
                    Text("✻")
                }
                .gaugeStyle(.accessoryCircularCapacity)
                .tint(offline ? Color.gray : head?.state == .limited ? WTheme.red : WTheme.level(head?.pressure))
                .opacity(offline ? 0.5 : 1)
            }
            .widgetURL(l.asks?.first.map { AppLink.chat($0.chat) })
            .keylineTint(WTheme.clay)
        }
    }
}

/// The Lock Screen card: the buddy and what it's feeling on the left, the accounts beside it, and under both the
/// buttons that answer the first chat waiting. iOS gives it 160 pt at most, so the accounts get denser as there
/// are more of them (`AccountsBlock`).
struct LockScreenLimits: View {
    let limits: LiveLimits
    let macName: String
    var offline = false
    var buddy = WidgetShare.Buddy.load()

    var body: some View {
        let ask = offline ? nil : limits.asks?.first
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 10) {
                if buddy.show {
                    StillBuddy(style: buddy.character, mood: LiveMood(limits, offline: offline).mood)
                        .frame(width: 56, height: 56)
                        .dimmed(offline)
                }
                VStack(alignment: .leading, spacing: 6) {
                    LiveHeader(limits: limits, macName: macName, offline: offline)
                    AccountsBlock(accounts: limits.accounts, hidden: limits.hidden, tight: ask != nil).dimmed(offline)
                }
            }
            if let ask { AskActions(ask: ask) }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }
}

/// The buddy standing still: a Live Activity can't animate, so it's one frame of the mood's pose.
struct StillBuddy: View {
    let style: BuddyStyle
    let mood: BuddyMood
    var body: some View {
        BuddyView(style: style, mood: mood, t: 0.3).accessibilityHidden(true)
    }
}

/// What the buddy feels about the state: the same moods and words as the app's chats-tab banner.
struct LiveMood {
    let mood: BuddyMood
    let headline: String

    init(_ l: LiveLimits, offline: Bool) {
        let waiting = max(l.prompts, l.asks?.count ?? 0)
        let usable = l.accounts.filter { $0.state != .offline }
        if l.sealed != nil {   // this iPhone's key didn't open it
            (mood, headline) = (.sleeping, "open session watch")
        } else if offline {
            let why = switch l.offline {
            case LiveLimits.Offline.sleep: "your mac is asleep"
            case LiveLimits.Offline.quit: "mac app quit"
            default: "can't see your mac"
            }
            (mood, headline) = (.sleeping, why)
        } else if waiting > 0 {
            (mood, headline) = (.needsYou, waiting > 1 ? "\(waiting) chats need you!" : "a chat needs you!")
        } else if !usable.isEmpty, usable.allSatisfy({ $0.state == .limited }) {
            (mood, headline) = (.error, usable.count > 1 ? "all accounts limited" : "limited")
        } else if l.working > 0 {
            (mood, headline) = (.busy, l.working > 1 ? "\(l.working) chats working" : "working on it")
        } else {
            (mood, headline) = (.sleeping, "all quiet")
        }
    }
}

/// The buddy's headline in its mood color, and one line under it: the chat waiting, when the limit lifts, or
/// which Mac this is.
struct LiveHeader: View {
    let limits: LiveLimits
    let macName: String
    var offline = false
    /// "2 working" on the right while a chat waits (the Dynamic Island has its own tags there).
    var trailing = true

    var body: some View {
        let m = LiveMood(limits, offline: offline)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(m.headline)
                    .font(WTheme.mono(14, .bold))
                    .foregroundStyle(offline ? WTheme.dim : BuddyPalette.accent(m.mood))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                if trailing, m.mood == .needsYou, limits.working > 0 {
                    Text("\(limits.working) working").font(WTheme.mono(11)).foregroundStyle(WTheme.yellow).fixedSize()
                }
            }
            Group {
                if offline {
                    let today = Calendar.current.isDateInToday(limits.updatedDate)
                    HStack(spacing: 0) {
                        Text("last seen ")
                        Text(limits.updatedDate, format: today ? .dateTime.hour().minute() : .dateTime.weekday().hour().minute())
                    }
                } else if m.mood == .needsYou, let ask = limits.asks?.first {
                    Text("\(ask.title) · \(ask.summary)")
                } else if m.mood == .error, let back = limits.accounts.compactMap(\.limitedUntilDate).filter({ $0 > Date() }).min() {
                    HStack(spacing: 0) {
                        Text("back in ")
                        Text(timerInterval: Date()...back, countsDown: true, showsHours: true).monospacedDigit()
                    }
                } else {
                    Text(macName)
                }
            }
            .font(WTheme.mono(10))
            .foregroundStyle(WTheme.dim)
            .lineLimit(1)
            .truncationMode(.middle)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The accounts, as dense as the room needs: two full lines each for one or two, one line each up to four, then
/// a two-column grid. `tight` (buttons below) allows half the height.
struct AccountsBlock: View {
    let accounts: [LiveLimits.Account]
    var hidden = 0
    var tight = false

    var body: some View {
        let maxShown = tight ? 4 : 8
        let shown = Array(accounts.prefix(maxShown))
        let more = hidden + accounts.count - shown.count
        VStack(alignment: .leading, spacing: 4) {
            if !tight && shown.count <= 2 {
                ForEach(shown) { AccountLine(account: $0, compact: true) }
            } else if shown.count <= (tight ? 2 : 4) {
                ForEach(shown) { AccountRow(account: $0) }
            } else {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                    ForEach(Array(stride(from: 0, to: shown.count, by: 2)), id: \.self) { i in
                        GridRow {
                            AccountTile(account: shown[i])
                            if i + 1 < shown.count { AccountTile(account: shown[i + 1]) } else { Color.clear.gridCellUnsizedAxes([.horizontal, .vertical]) }
                        }
                    }
                }
            }
            if more > 0 {
                Text("+\(more) more").font(WTheme.mono(9)).foregroundStyle(WTheme.dim)
            }
        }
    }
}

/// One account on one line: state dot, name, 5-hour meter and percent, and when it resets (or comes back).
struct AccountRow: View {
    let account: LiveLimits.Account

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(WTheme.color(account.state)).frame(width: 6, height: 6)
            Text(account.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle).layoutPriority(1)
            Spacer(minLength: 2)
            if account.state == .limited {
                Text("limited").foregroundStyle(WTheme.red)
                Countdown(date: account.limitedUntilDate).frame(maxWidth: 52, alignment: .trailing)
            } else {
                Meter(percent: account.five, height: 4).frame(width: 40)
                Text(WTheme.percent(account.five)).frame(minWidth: 30, alignment: .trailing)
                Countdown(date: account.fiveResetsDate, prefix: "↺")
                    .foregroundStyle(WTheme.dim)
                    .frame(maxWidth: 58, alignment: .trailing)
            }
        }
        .font(WTheme.mono(11))
        .accessibilityElement(children: .combine)
    }
}

/// One account in the grid: state dot, name, a short meter and the 5-hour percent.
struct AccountTile: View {
    let account: LiveLimits.Account

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(WTheme.color(account.state)).frame(width: 5, height: 5)
            Text(account.name).fontWeight(.semibold).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 2)
            if account.state == .limited {
                Text("lim").foregroundStyle(WTheme.red)
            } else {
                Meter(percent: account.five, height: 3).frame(width: 22)
                Text(WTheme.percent(account.five)).frame(minWidth: 26, alignment: .trailing)
            }
        }
        .font(WTheme.mono(10))
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// "◆2  3 working" — what needs you, at a glance. Just "offline" when the numbers can't be trusted.
struct StatusTags: View {
    let limits: LiveLimits
    var offline = false
    var body: some View {
        HStack(spacing: 6) {
            if offline {
                Text("○ offline").foregroundStyle(WTheme.dim)
            } else if limits.prompts > 0 || limits.working > 0 {
                tags
            } else {
                Text("idle").foregroundStyle(WTheme.dim)
            }
        }
        .lineLimit(1)
        .fixedSize()
    }

    @ViewBuilder private var tags: some View {
        if limits.prompts > 0 { Text("◆\(limits.prompts)").foregroundStyle(WTheme.clay) }
        if limits.working > 0 { Text("\(limits.working) working").foregroundStyle(WTheme.yellow) }
    }
}

/// One account: state dot, name, the 5-hour meter and the weekly figure, or how long until it's back.
struct AccountLine: View {
    let account: LiveLimits.Account
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Circle().fill(WTheme.color(account.state)).frame(width: 6, height: 6)
                Text(account.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                if !compact, let org = account.org {
                    Text(org).foregroundStyle(WTheme.dim).lineLimit(1)
                }
                Spacer(minLength: 4)
                trailing
            }
            .font(WTheme.mono(compact ? 11 : 12))
            if account.state != .limited {
                HStack(spacing: 6) {
                    Text("5h").foregroundStyle(WTheme.dim)
                    Meter(percent: account.five, height: compact ? 4 : 5)
                    Text(WTheme.percent(account.five)).frame(minWidth: 34, alignment: .trailing)
                    Text("7d").foregroundStyle(WTheme.dim)
                    Text(WTheme.percent(account.week)).foregroundStyle(WTheme.level(account.week))
                        .frame(minWidth: 34, alignment: .trailing)
                }
                .font(WTheme.mono(10))
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var trailing: some View {
        if account.state == .limited {
            HStack(spacing: 4) {
                Text("limited").foregroundStyle(WTheme.red)
                if let until = account.limitedUntilDate, until > Date() {
                    Text(timerInterval: Date()...until, countsDown: true, showsHours: true)
                        .monospacedDigit().multilineTextAlignment(.trailing).frame(maxWidth: 62)
                }
            }
        } else if let reset = account.fiveResetsDate, reset > Date() {
            HStack(spacing: 2) {
                Text("↺").foregroundStyle(WTheme.dim)
                Text(timerInterval: Date()...reset, countsDown: true, showsHours: true)
                    .monospacedDigit().multilineTextAlignment(.trailing).frame(maxWidth: 62)
            }
            .foregroundStyle(WTheme.dim)
        } else if account.working > 0 {
            Text("\(account.working) working").foregroundStyle(WTheme.yellow)
        } else {
            Text(WTheme.label(account.state)).foregroundStyle(WTheme.color(account.state))
        }
    }
}

extension View {
    /// Greys out numbers that may be out of date.
    func dimmed(_ on: Bool) -> some View { saturation(on ? 0 : 1).opacity(on ? 0.45 : 1) }
}

#if DEBUG
#Preview("Lock Screen", as: .content, using: LimitsActivityAttributes(macName: "MacBook Pro")) {
    LimitsLiveActivity()
} contentStates: {
    LiveLimits.sample
    LiveLimits.sampleMany
    LiveLimits.sampleAsks
    LiveLimits.sampleChoice
    LiveLimits.sampleOffline
    LiveLimits.sampleAsleep
}

private extension LiveLimits {
    static var sampleOffline: LiveLimits { var l = sample; l.connected = false; return l }
    static var sampleAsleep: LiveLimits { sample.goingOffline(LiveLimits.Offline.sleep) }
    static var sampleMany: LiveLimits {
        var l = sample
        let names = ["lajward.dev", "hamagan.com", "personal", "work", "client-a", "client-b", "side", "lab"]
        l.accounts = names.enumerated().map { i, n in
            var a = sample.accounts[i % sample.accounts.count]
            a.id = n; a.name = n; a.five = (i * 23) % 100
            return a
        }
        return l
    }
    static var sampleChoice: LiveLimits {
        var l = sampleAsks
        l.asks = Array(l.asks!.dropFirst())
        l.prompts = 2
        return l
    }
    static var sampleAsks: LiveLimits {
        var l = sample
        l.prompts = 3
        l.asks = [LiveAsk(id: "p1", chat: "c1", title: "Fix the login bug", account: "lajward.dev", summary: "Bash: swift test",
                          kind: .permission),
                  LiveAsk(id: "p2", chat: "c2", title: "Pick a database", account: "hamagan.com", summary: "Which database?",
                          kind: .choice, options: ["Postgres", "SQLite", "Neither"], question: "Which database?"),
                  LiveAsk(id: "p3", chat: "c3", title: "Plan the migration", account: "lajward.dev", summary: "Plan ready", kind: .plan)]
        return l
    }
}
#endif
