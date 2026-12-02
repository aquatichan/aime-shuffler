import Foundation

/// Deterministic problem of the day: the same bank gives the same pick on every device.
public enum DailyProblem {
    /// "2026-12-02" in the user's calendar.
    public static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Picks from `ids` (sorted first, so input order doesn't matter), seeded by the day.
    /// The band cycles through the week so the widget isn't always the hardest problems:
    /// callers pass the pool for `band(for:)`.
    public static func pick(date: Date, from ids: [String], calendar: Calendar = .current) -> String? {
        guard !ids.isEmpty else { return nil }
        var rng = SplitMix64(seed: seed(dayKey(date, calendar: calendar)))
        let sorted = ids.sorted()
        return sorted[Int(rng.next() % UInt64(sorted.count))]
    }

    /// Mon/Tue A1, Wed/Thu A2, Fri/Sat A3, Sun A2.
    public static func band(for date: Date, calendar: Calendar = .current) -> Band {
        switch calendar.component(.weekday, from: date) {  // 1 = Sunday
        case 2, 3: .a1
        case 6, 7: .a3
        default: .a2
        }
    }

    static func seed(_ s: String) -> UInt64 {
        // FNV-1a, stable across runs and platforms (unlike Hasher).
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in s.utf8 { h ^= UInt64(b); h = h &* 0x0000_0100_0000_01b3 }
        return h
    }
}

public struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    public init(seed: UInt64) { state = seed }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// What the app hands the widget through the App Group container.
public struct DailySnapshot: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var day: String  // dayKey
        public var problemID: String
        public var title: String
        public var band: String?
        public var text: String  // PlainMath version of the statement
        public var hasFigure: Bool

        public init(day: String, problemID: String, title: String, band: String?, text: String, hasFigure: Bool) {
            self.day = day; self.problemID = problemID; self.title = title; self.band = band
            self.text = text; self.hasFigure = hasFigure
        }
    }

    public var entries: [Entry]
    public var solvedIDs: [String]  // daily problems the student has solved
    public var streak: Int  // consecutive days up to today with the daily problem solved
    public var updated: Date

    public init(entries: [Entry], solvedIDs: [String], streak: Int, updated: Date) {
        self.entries = entries; self.solvedIDs = solvedIDs; self.streak = streak; self.updated = updated
    }

    public func entry(for date: Date, calendar: Calendar = .current) -> Entry? {
        let key = DailyProblem.dayKey(date, calendar: calendar)
        return entries.first { $0.day == key }
    }

    public static let appGroup = "group.local.aimeshuffler"
    public static let fileName = "daily.json"
    public static let urlScheme = "aimeshuffler"

    public static func deepLink(problemID: String) -> URL {
        URL(string: "\(urlScheme)://problem/\(problemID)")!
    }

    /// Streak counting back from today (today counts only if solved; an unsolved
    /// today doesn't break a streak that ran through yesterday).
    public static func streak(solvedDays: Set<String>, today: Date, calendar: Calendar = .current) -> Int {
        var n = 0
        var day = today
        if !solvedDays.contains(DailyProblem.dayKey(day, calendar: calendar)) {
            day = calendar.date(byAdding: .day, value: -1, to: day)!
        }
        while solvedDays.contains(DailyProblem.dayKey(day, calendar: calendar)) {
            n += 1
            day = calendar.date(byAdding: .day, value: -1, to: day)!
        }
        return n
    }
}
