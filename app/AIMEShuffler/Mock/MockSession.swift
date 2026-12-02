import AIMECore
import Foundation
import SwiftData

/// Drives one mock AIME: navigation, per-problem time, auto-submit at the deadline.
@MainActor @Observable final class MockSession {
    let test: MockTest
    let problems: [Problem]
    let figureURLs: [URL?]
    var index = 0
    private var shownSince = Date.now
    private weak var app: AppModel?

    init(test: MockTest, store: ProblemStore, app: AppModel) {
        self.test = test
        self.app = app
        // Keep the test's order even if the bank returns rows in another order.
        let byID = Dictionary(uniqueKeysWithValues: ((try? store.problems(ids: test.problemIDs)) ?? []).map { ($0.id, $0) })
        problems = test.problemIDs.compactMap { byID[$0] }
        figureURLs = problems.map { $0.figures.first.map(store.figureURL) }
    }

    var isFinished: Bool { test.finished != nil }
    var current: Problem { problems[index] }
    var remaining: TimeInterval { test.deadline.timeIntervalSinceNow }
    var answeredCount: Int { test.answers.filter { !$0.isEmpty }.count }

    var answer: String {
        get { test.answers[index] }
        set { test.answers[index] = MockExam.sanitize(newValue) }
    }

    func go(to i: Int) {
        guard i != index, problems.indices.contains(i) else { return }
        accumulateTime()
        index = i
    }

    func toggleFlag() { test.flagged[index].toggle() }

    /// Called by the view's clock tick.
    func tick() {
        if !isFinished && remaining <= 0 { submit() }
    }

    func submit() {
        guard !isFinished else { return }
        accumulateTime()
        let result = MockExam.score(answers: test.answers, problems: problems)
        test.correct = result.correct
        test.score = result.score
        test.finished = min(Date.now, test.deadline)
        // Each problem counts as an attempt (no hints were possible), so misses enter review.
        for (k, p) in problems.enumerated() {
            let a = test.answers[k]
            app?.recordAttempt(problem: p, answer: a, verdict: result.correct[k] ? "correct" : (a.isEmpty ? "blank" : "incorrect"),
                               correct: result.correct[k], seconds: test.secondsOnProblem[k], usedHints: false, final: true)
        }
    }

    private func accumulateTime() {
        guard !isFinished else { return }
        let now = Date.now
        test.secondsOnProblem[index] += now.timeIntervalSince(shownSince)
        shownSince = now
    }
}
