import AIMECore
import Foundation
import SwiftData

/// Drives one mock AIME: the part/break schedule, navigation within the current part,
/// per-problem time, and auto-submit when the last part ends.
@MainActor @Observable final class MockSession {
    let test: MockTest
    let problems: [Problem]
    let figureURLs: [URL?]
    var index = 0
    private var shownSince = Date.now
    private weak var app: AppModel?
    /// Re-read on every clock tick so the view follows the schedule.
    private(set) var phase: MockPhase

    init(test: MockTest, store: ProblemStore, app: AppModel) {
        self.test = test
        self.app = app
        // Keep the test's order even if the bank returns rows in another order.
        let byID = Dictionary(uniqueKeysWithValues: ((try? store.problems(ids: test.problemIDs)) ?? []).map { ($0.id, $0) })
        problems = test.problemIDs.compactMap { byID[$0] }
        figureURLs = problems.map { $0.figures.first.map(store.figureURL) }
        phase = test.phase()
        if case .part(let p, _) = phase { index = test.format.problems(inPart: p).lowerBound }
    }

    var isFinished: Bool { test.finished != nil }
    var current: Problem { problems[index] }
    var answeredCount: Int { test.answers.filter { !$0.isEmpty }.count }

    /// Problems open right now (the current part's); empty during a break.
    var openRange: Range<Int> {
        if case .part(let p, _) = phase { return test.format.problems(inPart: p) }
        return 0..<0
    }

    var currentPart: Int? {
        if case .part(let p, _) = phase { return p }
        return nil
    }

    var isLastPart: Bool { currentPart == test.format.parts.count - 1 }

    var answer: String {
        get { test.answers[index] }
        set { if openRange.contains(index) { test.answers[index] = MockExam.sanitize(newValue) } }
    }

    func go(to i: Int) {
        guard i != index, openRange.contains(i) else { return }
        accumulateTime()
        index = i
    }

    func toggleFlag() { test.flagged[index].toggle() }

    /// Called every second by the view and when the app comes back to the foreground.
    func tick() {
        guard !isFinished else { return }
        let new = test.phase()
        guard new != phase else { return }
        accumulateTime()
        phase = new
        switch new {
        case .part(let p, _):
            index = test.format.problems(inPart: p).lowerBound  // the next part starts at its first problem
        case .breakTime:
            break
        case .finished:
            submit()
        }
    }

    /// "Finish part 1 early": its answers lock and the break starts now.
    func endCurrentPartEarly() {
        guard let p = currentPart else { return }
        accumulateTime()
        if p == 0 { test.part1EndedAt = .now } else { test.part2EndedAt = .now }
        tick()
    }

    func skipBreak() {
        test.breakEndedAt = .now
        tick()
    }

    func submit() {
        guard !isFinished else { return }
        accumulateTime()
        let result = MockExam.score(answers: test.answers, problems: problems)
        test.correct = result.correct
        test.score = result.score
        test.finished = .now
        phase = .finished
        // Each problem counts as an attempt in this test's session (no hints were possible).
        for (k, p) in problems.enumerated() {
            let a = test.answers[k]
            app?.recordAttempt(problem: p, answer: a, verdict: result.correct[k] ? "correct" : (a.isEmpty ? "blank" : "incorrect"),
                               correct: result.correct[k], seconds: test.secondsOnProblem[k], usedHints: false,
                               final: true, sessionID: test.sessionID)
        }
    }

    private func accumulateTime() {
        guard !isFinished, openRange.contains(index) else { shownSince = .now; return }
        let now = Date.now
        test.secondsOnProblem[index] += now.timeIntervalSince(shownSince)
        shownSince = now
    }
}
