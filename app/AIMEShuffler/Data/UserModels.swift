import AIMECore
import Foundation
import SwiftData

// User data lives in SwiftData, separate from the read-only problem bank, so a
// rebuilt bank never touches progress. Every property has a default so the
// models are CloudKit-compatible when sync is turned on.

@Model final class Attempt {
    var problemID: String = ""
    var date: Date = Date.now
    var answer: String = ""
    var verdict: String = "incorrect"  // correct | incorrect | ai_correct | ai_incorrect | revealed
    var seconds: Double = 0
    var usedHints: Bool = false
    var band: String?
    var topics: [String] = []
    var source: String = ""
    /// One practice visit or one mock test. Wrong-then-right within a session still counts as solved.
    var sessionID: String = ""

    init(problemID: String, answer: String, verdict: String, seconds: Double, usedHints: Bool, problem: Problem,
         sessionID: String) {
        self.sessionID = sessionID
        self.problemID = problemID
        self.answer = answer
        self.verdict = verdict
        self.seconds = seconds
        self.usedHints = usedHints
        self.band = problem.band?.rawValue
        self.topics = problem.topics
        self.source = problem.source
    }

    var isCorrect: Bool { verdict == "correct" || verdict == "ai_correct" }
}

@Model final class ReviewRecord {
    var problemID: String = ""
    var stateJSON: Data = Data()
    var due: Date = Date.now

    init(problemID: String, state: ReviewState) {
        self.problemID = problemID
        self.stateJSON = (try? JSONEncoder().encode(state)) ?? Data()
        self.due = state.due
    }

    var state: ReviewState? {
        get { try? JSONDecoder().decode(ReviewState.self, from: stateJSON) }
        set {
            guard let newValue else { return }
            stateJSON = (try? JSONEncoder().encode(newValue)) ?? Data()
            due = newValue.due
        }
    }
}

@Model final class ProblemNote {
    var problemID: String = ""
    var text: String = ""
    var favorite: Bool = false
    var flaggedBadData: Bool = false
    var flagReason: String = ""
    var updated: Date = Date.now

    init(problemID: String) { self.problemID = problemID }
}

/// Chat transcript + whiteboard for one problem.
@Model final class TutorThread {
    var problemID: String = ""
    var provider: String = ""
    var historyJSON: Data = Data("[]".utf8)  // provider wire-format messages
    var displayJSON: Data = Data("[]".utf8)  // [ChatItem] for the UI
    var boardJSON: Data = Data()
    var inkData: Data = Data()  // PKDrawing data on iOS, stroke JSON on macOS
    var updated: Date = Date.now

    init(problemID: String) { self.problemID = problemID }
}

/// A timed mock AIME. The clock is wall time from `started`, like the real test:
/// it keeps running if the app is closed, and an unfinished test resumes on relaunch.
@Model final class MockTest {
    var title: String = "Mock AIME"
    var kind: String = "generated"  // generated | past
    var started: Date = Date.now
    var timeLimit: Double = 3 * 3600
    var finished: Date?
    var problemIDs: [String] = []
    var answers: [String] = []
    var flagged: [Bool] = []
    var secondsOnProblem: [Double] = []
    var correct: [Bool] = []
    var score: Int = 0
    /// "split" (8 + 7 with a break) or "classic" (15 in one block).
    var formatID: String = "classic"
    var part1EndedAt: Date?
    var part2EndedAt: Date?
    var breakEndedAt: Date?

    init(title: String, kind: String, problemIDs: [String], format: MockFormat) {
        self.title = title
        self.kind = kind
        self.problemIDs = problemIDs
        self.formatID = format.id
        self.timeLimit = format.parts.reduce(0) { $0 + $1.seconds }
        self.answers = Array(repeating: "", count: problemIDs.count)
        self.flagged = Array(repeating: false, count: problemIDs.count)
        self.secondsOnProblem = Array(repeating: 0, count: problemIDs.count)
    }

    var format: MockFormat { formatID == "split" ? .split : .classic(seconds: timeLimit) }

    func phase(at now: Date = .now) -> MockPhase {
        format.phase(started: started, partEndedEarly: [part1EndedAt, part2EndedAt], breakEndedEarly: [breakEndedAt], now: now)
    }

    var sessionID: String { "mock-\(Int(started.timeIntervalSince1970))" }
}
