import Foundation

/// A problem that can go into a generated mock AIME.
public struct MockCandidate: Equatable, Sendable {
    public var id: String
    public var band: Band
    public var difficulty: Double
    public var topics: [String]

    public init(id: String, band: Band, difficulty: Double, topics: [String] = []) {
        self.id = id; self.band = band; self.difficulty = difficulty; self.topics = topics
    }
}

/// A real past contest in the bank (all 15 problems present).
public struct PastContest: Hashable, Sendable, Identifiable {
    public var year: Int
    public var season: String?  // I / II, nil before 2000
    public var id: String { season.map { "\(year)-\($0)" } ?? "\(year)" }
    public var title: String { "\(year) AIME\(season.map { " \($0)" } ?? "")" }

    public init(year: Int, season: String?) { self.year = year; self.season = season }
}

public enum MockExam {
    public static let length = 15
    public static let defaultTimeLimit: TimeInterval = 3 * 3600

    public enum GenerateError: Error, Equatable {
        case notEnough(band: Band, have: Int, need: Int)
    }

    /// 5 problems from each band, in increasing difficulty: #1-5 from A1, #6-10 from A2, #11-15 from A3.
    /// Within a band it avoids repeating a topic until every topic in the pool has been used,
    /// so a mock isn't five geometry problems in a row.
    public static func generate<G: RandomNumberGenerator>(from candidates: [MockCandidate], using rng: inout G) throws -> [String] {
        var out: [String] = []
        for band in Band.allCases {
            let pool = candidates.filter { $0.band == band }.shuffled(using: &rng)
            guard pool.count >= 5 else { throw GenerateError.notEnough(band: band, have: pool.count, need: 5) }
            var chosen: [MockCandidate] = []
            var usedTopics = Set<String>()
            for c in pool where chosen.count < 5 {
                let fresh = c.topics.isEmpty || !c.topics.contains(where: usedTopics.contains)
                if fresh {
                    chosen.append(c)
                    usedTopics.formUnion(c.topics)
                }
            }
            for c in pool where chosen.count < 5 && !chosen.contains(c) { chosen.append(c) }  // topics ran out
            out += chosen.sorted { $0.difficulty < $1.difficulty }.map(\.id)
        }
        return out
    }

    public struct Result: Equatable, Sendable {
        public var correct: [Bool]
        public var score: Int { correct.filter { $0 }.count }
    }

    /// AIME scoring: one point per correct answer, blanks and wrong answers score 0.
    /// Answers the local checker can't decide (non-integer formats) count as wrong here;
    /// the results screen lets the student re-check them.
    public static func score(answers: [String], problems: [Problem]) -> Result {
        Result(correct: zip(answers, problems).map { a, p in
            !a.trimmingCharacters(in: .whitespaces).isEmpty && AnswerChecker.check(a, against: p) == .correct
        })
    }

    /// Normalizes typed input to AIME form: digits only, at most 3.
    public static func sanitize(_ s: String) -> String {
        String(s.filter(\.isNumber).prefix(3))
    }

    /// "2:59:12" / "4:05"
    public static func clock(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded(.down)))
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }
}

// MARK: timing format

/// How a mock is timed: one or more parts, each with its own problems and clock,
/// separated by breaks.
public struct MockFormat: Codable, Equatable, Sendable {
    public struct Part: Codable, Equatable, Sendable {
        public var count: Int
        public var seconds: TimeInterval
        public init(count: Int, seconds: TimeInterval) { self.count = count; self.seconds = seconds }
    }

    public var id: String
    public var parts: [Part]
    public var breakSeconds: TimeInterval

    public init(id: String, parts: [Part], breakSeconds: TimeInterval) {
        self.id = id; self.parts = parts; self.breakSeconds = breakSeconds
    }

    /// Problems 1-8 in 90 minutes, a 10-minute break, then problems 9-15 in 90 minutes.
    public static let split = MockFormat(id: "split",
                                         parts: [Part(count: 8, seconds: 90 * 60), Part(count: 7, seconds: 90 * 60)],
                                         breakSeconds: 10 * 60)

    /// All 15 problems in one block.
    public static func classic(seconds: TimeInterval = MockExam.defaultTimeLimit) -> MockFormat {
        MockFormat(id: "classic", parts: [Part(count: 15, seconds: seconds)], breakSeconds: 0)
    }

    /// Problem indices (0-based) in part i.
    public func problems(inPart i: Int) -> Range<Int> {
        let start = parts.prefix(i).reduce(0) { $0 + $1.count }
        return start..<(start + parts[i].count)
    }

    /// Latest possible finish, if nothing is ended early.
    public var maxDuration: TimeInterval {
        parts.reduce(0) { $0 + $1.seconds } + breakSeconds * Double(max(parts.count - 1, 0))
    }
}

public enum MockPhase: Equatable, Sendable {
    case part(index: Int, endsAt: Date)
    case breakTime(afterPart: Int, endsAt: Date)
    case finished
}

extension MockFormat {
    /// Where the test stands at `now`. The clock is wall time from `started`.
    /// - partEndedEarly[i]: when the student finished part i before its time ran out.
    /// - breakEndedEarly[i]: when the student skipped the break after part i.
    public func phase(started: Date, partEndedEarly: [Date?], breakEndedEarly: [Date?], now: Date) -> MockPhase {
        var t = started
        for i in parts.indices {
            let deadline = t.addingTimeInterval(parts[i].seconds)
            let end = min(partEndedEarly[safe: i].flatMap { $0 } ?? deadline, deadline)
            if now < end { return .part(index: i, endsAt: end) }
            t = end
            if i < parts.count - 1, breakSeconds > 0 {
                let breakDeadline = t.addingTimeInterval(breakSeconds)
                let breakEnd = min(max(breakEndedEarly[safe: i].flatMap { $0 } ?? breakDeadline, t), breakDeadline)
                if now < breakEnd { return .breakTime(afterPart: i, endsAt: breakEnd) }
                t = breakEnd
            }
        }
        return .finished
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
