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

    init(problemID: String, answer: String, verdict: String, seconds: Double, usedHints: Bool, problem: Problem) {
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

@Model final class MockTest {
    var started: Date = Date.now
    var finished: Date?
    var problemIDs: [String] = []
    var answers: [String] = []
    var score: Int = 0

    init(problemIDs: [String]) {
        self.problemIDs = problemIDs
        self.answers = Array(repeating: "", count: problemIDs.count)
    }
}
