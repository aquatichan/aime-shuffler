import Foundation

/// One status per problem, from its whole attempt history.
///
/// Attempts are grouped into sessions (one practice visit, or one mock test). A session
/// counts as correct if any attempt in it was correct.
/// - unattempted: no attempts
/// - correct / incorrect: one session so far
/// - reattempted: came back to it in a later session, and the latest session was correct
/// - hole: came back to it in a later session, and the latest session was still wrong
public enum ProblemStatus: String, CaseIterable, Codable, Sendable {
    case unattempted, correct, incorrect, reattempted, hole

    public var label: String {
        switch self {
        case .unattempted: "Not tried"
        case .correct: "Correct"
        case .incorrect: "Incorrect"
        case .reattempted: "Reattempted"
        case .hole: "Hole"
        }
    }

    public var explanation: String {
        switch self {
        case .unattempted: "No attempts yet"
        case .correct: "Solved the first time"
        case .incorrect: "Missed (or revealed) on the only try so far"
        case .reattempted: "Tried again later and got it right"
        case .hole: "Tried again later and still missed it"
        }
    }

    public static func compute(_ attempts: [AttemptRecord]) -> ProblemStatus {
        let sessions = Dictionary(grouping: attempts, by: \.session)
            .map { (start: $0.value.map(\.date).min()!, correct: $0.value.contains(where: \.correct)) }
            .sorted { $0.start < $1.start }
        guard let last = sessions.last else { return .unattempted }
        if sessions.count == 1 { return last.correct ? .correct : .incorrect }
        return last.correct ? .reattempted : .hole
    }
}

public struct AttemptRecord: Equatable, Sendable {
    public var session: String
    public var date: Date
    public var correct: Bool

    public init(session: String, date: Date, correct: Bool) {
        self.session = session; self.date = date; self.correct = correct
    }
}

public enum ISOTime {
    /// "2026-12-02T14:03:11-08:00" in the given zone (the device's by default).
    public static func string(_ date: Date, timeZone: TimeZone = .current) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = timeZone
        return f.string(from: date)
    }
}
