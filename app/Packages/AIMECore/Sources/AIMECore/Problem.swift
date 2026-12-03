import Foundation

/// A row of `problem` in problems.sqlite (see pipeline/aime_pipeline/build/bundle.py).
public struct Problem: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var source: String
    public var contest: String
    public var year: Int
    public var season: String?
    public var round: String?
    public var number: Int
    public var statement: String
    public var answer: String?
    public var answerFormat: AnswerFormat?
    public var choices: [String: String]
    public var difficulty: Double?
    public var band: Band?
    public var confidence: Double
    public var topics: [String]
    public var asy: [String]
    public var figures: [String]
    public var sourceURL: String?
    public var attribution: String?
    public var flags: [String]

    public init(
        id: String, source: String, contest: String, year: Int, season: String? = nil, round: String? = nil,
        number: Int, statement: String, answer: String? = nil, answerFormat: AnswerFormat? = nil,
        choices: [String: String] = [:], difficulty: Double? = nil, band: Band? = nil, confidence: Double = 1,
        topics: [String] = [], asy: [String] = [], figures: [String] = [], sourceURL: String? = nil,
        attribution: String? = nil, flags: [String] = []
    ) {
        self.id = id; self.source = source; self.contest = contest; self.year = year; self.season = season
        self.round = round; self.number = number; self.statement = statement; self.answer = answer
        self.answerFormat = answerFormat; self.choices = choices; self.difficulty = difficulty; self.band = band
        self.confidence = confidence; self.topics = topics; self.asy = asy; self.figures = figures
        self.sourceURL = sourceURL; self.attribution = attribution; self.flags = flags
    }

    /// "2019 AIME I #7", "HMMT February 2018 · geo #6"
    public var title: String {
        switch contest {
        case "AIME", "AMC 12", "AHSME":
            let s = season.map { " \($0)" } ?? ""
            let c = contest == "AMC 12" && season != nil ? "AMC 12" : contest
            return "\(year) \(c)\(s) #\(number)"
        default:
            let r = round.map { " · \($0)" } ?? ""
            return "\(contest) \(year)\(r) #\(number)"
        }
    }
}

public enum AnswerFormat: String, Codable, Sendable, CaseIterable {
    case integer0to999 = "integer_0_999"
    case integer
    case rational
    case expression
    case choice
}

public enum Band: String, Codable, Sendable, CaseIterable, Comparable {
    case a1 = "A1", a2 = "A2", a3 = "A3"

    public var label: String {
        switch self {
        case .a1: "AIME 1–5"
        case .a2: "AIME 6–10"
        case .a3: "AIME 11–15"
        }
    }

    public static func < (l: Band, r: Band) -> Bool { l.rawValue < r.rawValue }
}

public struct ProblemSolution: Codable, Hashable, Sendable, Identifiable {
    public var problemID: String
    public var idx: Int
    public var body: String
    public var author: String?
    public var sourceURL: String?
    public var id: String { "\(problemID)#\(idx)" }

    public init(problemID: String, idx: Int, body: String, author: String? = nil, sourceURL: String? = nil) {
        self.problemID = problemID; self.idx = idx; self.body = body; self.author = author; self.sourceURL = sourceURL
    }
}

/// The four topics the pipeline tags problems with (`enrich --tasks topics`).
public enum MathTopic: String, CaseIterable, Codable, Sendable {
    case algebra = "Algebra"
    case numberTheory = "Number Theory"
    case combinatorics = "Combinatorics"
    case geometry = "Geometry"

    public var short: String {
        switch self {
        case .algebra: "Alg"
        case .numberTheory: "NT"
        case .combinatorics: "Combo"
        case .geometry: "Geo"
        }
    }
}

/// Where a problem's difficulty number comes from.
public enum DifficultySource: Sendable, Equatable {
    /// Real AIME/AMC problems: their position on the contest.
    case contestPosition
    /// Placed by an AI against a ladder of real AIME problems.
    case aiRated
    /// Only guessed from the problem's position in its tournament round.
    case roundPosition

    public var explanation: String {
        switch self {
        case .contestPosition: "From the problem's number on the real contest."
        case .aiRated: "An AI compared this problem with real AIME problems #1–15 and placed it among them."
        case .roundPosition: "A guess from where the problem sits in its round. Not yet compared with AIME problems."
        }
    }
}

extension Problem {
    public var difficultySource: DifficultySource {
        if flags.contains("difficulty_ai") { return .aiRated }
        if flags.contains("difficulty_prior") { return .roundPosition }
        return .contestPosition
    }

    /// Roughly which AIME problem number this matches, from the rating (3.0 = #1 ... 6.0 = #15).
    public var aimePosition: Int? {
        guard let d = difficulty else { return nil }
        return min(15, max(1, Int(((d - 3.0) * 14 / 3 + 1).rounded())))
    }

    public var knownTopics: [MathTopic] { topics.compactMap(MathTopic.init(rawValue:)) }
}

extension ProblemSolution {
    /// Written by the pipeline's AI, with its final answer checked against the official one.
    public var isAIWritten: Bool { author?.hasPrefix("AI-written") ?? false }
}
