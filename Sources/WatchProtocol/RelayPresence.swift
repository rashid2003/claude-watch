import Foundation

/// Why the relay turned a phone away from a Mac that isn't connected to it. The relay closes the phone's socket with
/// `mac offline` (older relays, or a phone that didn't ask for more) or `mac offline;since=<epoch s>;why=<sleep|gone>`
/// once the phone asks with `?presence=1`: `sleep` when the Mac said it was going to sleep, `gone` when its control
/// socket just closed.
public struct RelayOffline: Equatable, Sendable {
    public enum Why: String, Sendable { case sleep, gone }

    public static let prefix = "mac offline"

    public var why: Why?
    public var since: Date?

    public init(why: Why?, since: Date?) {
        self.why = why
        self.since = since
    }

    /// nil when `reason` isn't an offline close at all.
    public init?(reason: String) {
        guard reason.hasPrefix(Self.prefix) else { return nil }
        for part in reason.dropFirst(Self.prefix.count).split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard kv.count == 2 else { continue }
            switch kv[0] {
            case "since": since = Double(kv[1]).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
            case "why": why = Why(rawValue: kv[1])
            default: break
            }
        }
    }

    /// The close reason the relay sends (kept here so both sides agree; the relay builds the same in TypeScript).
    public var reason: String {
        var r = Self.prefix
        if let since { r += ";since=\(Int(since.timeIntervalSince1970))" }
        if let why { r += ";why=\(why.rawValue)" }
        return r
    }

    /// What the phone shows: "Your Mac is asleep since 23:13. Wake it, or …", "Your Mac went offline at 23:13."
    public func message(now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
        guard let since else {
            return "Your Mac isn't connected to the relay. Is Session Watch running with the relay on?"
        }
        let t = Self.when(since, now: now, calendar: calendar, locale: locale)
        switch why {
        case .sleep:
            return "Your Mac is asleep since \(t.since). Wake it, or turn on Keep awake in Session Watch settings."
        case .gone, nil:
            return "Your Mac went offline \(t.at)."
        }
    }

    /// "23:13" today, "yesterday 23:13", else "Dec 3, 23:13"; `at` reads after "went offline".
    static func when(_ d: Date, now: Date, calendar: Calendar, locale: Locale) -> (since: String, at: String) {
        let time = DateFormatter()
        time.locale = locale
        time.timeZone = calendar.timeZone
        time.dateStyle = .none
        time.timeStyle = .short
        let clock = time.string(from: d)
        if calendar.isDate(d, inSameDayAs: now) { return (clock, "at \(clock)") }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(d, inSameDayAs: y) {
            return ("yesterday \(clock)", "yesterday at \(clock)")
        }
        let day = DateFormatter()
        day.locale = locale
        day.timeZone = calendar.timeZone
        day.setLocalizedDateFormatFromTemplate("MMMd")
        let date = day.string(from: d)
        return ("\(date), \(clock)", "on \(date) at \(clock)")
    }
}

extension RelayInfo {
    /// The phone's stream URL, asking for the long offline reason (`RelayOffline`). Older relays ignore the query.
    public var phonePresenceURL: URL? {
        guard let u = phoneURL, var c = URLComponents(url: u, resolvingAgainstBaseURL: false) else { return nil }
        c.queryItems = [URLQueryItem(name: "presence", value: "1")]
        return c.url
    }
}
