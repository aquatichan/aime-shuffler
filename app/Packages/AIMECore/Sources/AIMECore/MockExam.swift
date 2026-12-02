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
