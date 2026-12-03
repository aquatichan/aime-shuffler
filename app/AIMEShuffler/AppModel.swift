import AIMECore
import Foundation
import SwiftData
import SwiftUI

/// App-wide state: the problem bank, settings, network reachability and the current practice problem.
@MainActor @Observable final class AppModel {
    let settings = AppSettings()
    let reachability: LocalReachability
    var store: ProblemStore?
    var storeError: String?
    var practice: PracticeModel?
    var mock: MockSession?
    /// What the detail area shows. The app opens on home.
    enum Screen { case home, practice, problems, stats }
    var screen: Screen = .home
    var showSettings = false
    var emptyFilterMessage: String?
    var modelContext: ModelContext? {
        didSet { if oldValue == nil { resumeUnfinishedMock(); refreshDaily() } }
    }

    init() {
        let s = settings
        reachability = LocalReachability(endpoint: { s.localEndpoint })
        loadStore()
    }

    func loadStore() {
        do {
            store = try ProblemStore.open()
            storeError = nil
        } catch {
            store = nil
            storeError = error.localizedDescription
        }
    }

    // MARK: shuffle

    /// `tweak` narrows the saved filters for this one pick (the home screen's level and topic buttons).
    func shuffle(_ tweak: ((inout ProblemFilter) -> Void)? = nil) {
        var filter = settings.filter
        tweak?(&filter)
        guard mock == nil, let store, let ctx = modelContext else { return }  // no shuffling mid-test
        let attempts = (try? ctx.fetch(FetchDescriptor<Attempt>())) ?? []
        let seen = Set(attempts.map(\.problemID))
        var excluding = settings.unseenOnly ? seen : []
        if let current = practice?.problem.id { excluding.insert(current) }  // never re-serve the same one

        var picked: Problem?
        if settings.weighted {
            // Weighted: review-due problems x3, weak topics up to x2.
            let reviews = (try? ctx.fetch(FetchDescriptor<ReviewRecord>())) ?? []
            let due = Set(reviews.filter { $0.due <= .now }.map(\.problemID))
            let accuracy = topicAccuracy(attempts)
            if let cands = try? store.candidates(filter, excluding: excluding) {
                let weights = cands.map { c -> (id: String, weight: Double) in
                    let accs = c.topics.compactMap { accuracy[$0] }
                    let acc = accs.isEmpty ? nil : accs.reduce(0, +) / Double(accs.count)
                    return (c.id, WeightedPicker.weight(reviewDue: due.contains(c.id), topicAccuracy: acc))
                }
                var rng = SystemRandomNumberGenerator()
                if let id = WeightedPicker().pick(weights, using: &rng) { picked = try? store.problem(id: id) }
            }
        } else {
            picked = try? store.randomProblem(filter, excluding: excluding)
        }
        guard let p = picked else {
            emptyFilterMessage = "No problems match these filters."
            return
        }
        emptyFilterMessage = nil
        open(p)
    }

    func reviewQueue() -> [String] {
        guard let ctx = modelContext else { return [] }
        let now = Date.now
        let d = FetchDescriptor<ReviewRecord>(predicate: #Predicate { $0.due <= now }, sortBy: [SortDescriptor(\.due)])
        return ((try? ctx.fetch(d)) ?? []).map(\.problemID)
    }

    /// `review: true` opens with solutions and the tutor unlocked and records no new attempt
    /// (used from mock results and the review queue's history).
    func open(id: String, review: Bool = false) {
        if let p = try? store?.problem(id: id) { open(p, review: review) }
    }

    func open(_ p: Problem, review: Bool = false) {
        guard let store, let ctx = modelContext else { return }
        mock = nil
        screen = .practice
        practice = PracticeModel(problem: p, store: store, app: self, context: ctx, review: review)
    }

    // MARK: attempts + review

    /// Records an attempt. On a final attempt the problem is (re)scheduled for review:
    /// problems already in review always get rescheduled; new ones enter review only
    /// when missed, revealed, slow or hint-assisted.
    func recordAttempt(problem: Problem, answer: String, verdict: String, correct: Bool,
                       seconds: Double, usedHints: Bool, final: Bool, sessionID: String) {
        guard let ctx = modelContext else { return }
        let a = Attempt(problemID: problem.id, answer: answer, verdict: verdict, seconds: seconds,
                        usedHints: usedHints, problem: problem, sessionID: sessionID)
        ctx.insert(a)
        guard final else { return }
        let grade = ReviewScheduler.grade(correct: correct, usedHints: usedHints, seconds: seconds, band: problem.band)
        let pid = problem.id
        let rec = (try? ctx.fetch(FetchDescriptor<ReviewRecord>(predicate: #Predicate { $0.problemID == pid })))?.first
        let next = ReviewScheduler.next(rec?.state, grade: grade, now: .now)
        if let rec {
            rec.state = next
        } else if grade == .again || grade == .hard {
            ctx.insert(ReviewRecord(problemID: pid, state: next))
        }
        if correct { markDailySolved(problem.id) }
    }

    // MARK: mock AIME

    enum MockKind: Hashable {
        case generated(sources: Set<String>, unseenOnly: Bool)
        case past(PastContest)
    }

    func startMock(_ kind: MockKind, format: MockFormat) throws {
        guard let store, let ctx = modelContext else { return }
        let ids: [String]
        let title: String
        switch kind {
        case .generated(let sources, let unseenOnly):
            let seen = unseenOnly ? Set(((try? ctx.fetch(FetchDescriptor<Attempt>())) ?? []).map(\.problemID)) : []
            var rng = SystemRandomNumberGenerator()
            ids = try MockExam.generate(from: store.mockCandidates(sources: sources, excluding: seen), using: &rng)
            title = "Mock AIME · " + Date.now.formatted(date: .abbreviated, time: .omitted)
        case .past(let c):
            ids = try store.contestProblemIDs(c)
            title = c.title
        }
        let test = MockTest(title: title, kind: { if case .past = kind { return "past" } else { return "generated" } }(),
                            problemIDs: ids, format: format)
        ctx.insert(test)
        try? ctx.save()
        practice = nil
        screen = .practice
        mock = MockSession(test: test, store: store, app: self)
    }

    func openMock(_ test: MockTest) {
        guard let store else { return }
        practice = nil
        screen = .practice
        mock = MockSession(test: test, store: store, app: self)
    }

    /// Go to a screen from the sidebar. An open mock is left running (resume it from the sidebar),
    /// so the detail column never shows something other than what was picked.
    func show(_ s: Screen) {
        if mock != nil { closeMock() }
        screen = s
    }

    func closeMock() {
        try? modelContext?.save()
        mock = nil
    }

    private func resumeUnfinishedMock() {
        guard let ctx = modelContext else { return }
        let d = FetchDescriptor<MockTest>(predicate: #Predicate { $0.finished == nil }, sortBy: [SortDescriptor(\.started, order: .reverse)])
        guard let t = (try? ctx.fetch(d))?.first else { return }
        openMock(t)
        mock?.tick()  // submits right away if the deadline passed while the app was closed
    }

    private func topicAccuracy(_ attempts: [Attempt]) -> [String: Double] {
        var tot: [String: (Int, Int)] = [:]
        for a in attempts {
            for t in a.topics { tot[t, default: (0, 0)].0 += a.isCorrect ? 1 : 0; tot[t, default: (0, 0)].1 += 1 }
        }
        return tot.mapValues { Double($0.0) / Double(max($0.1, 1)) }
    }
}

/// State for the problem on screen.
@MainActor @Observable final class PracticeModel {
    let problem: Problem
    let solutions: [ProblemSolution]
    let figureURL: URL?
    let tutor: TutorSession
    var startedAt = Date.now
    var finishedAt: Date?
    var answerText = ""
    var verdict: AnswerVerdict?
    var solutionsRevealed = false
    var aiTab: AITab = .chat
    private var hintsUsed = false
    private let context: ModelContext
    private weak var app: AppModel?
    /// This visit to the problem; every attempt made before leaving it shares the id.
    let sessionID = "practice-" + UUID().uuidString

    enum AITab: String, CaseIterable { case chat = "Chat", board = "Board" }

    init(problem: Problem, store: ProblemStore, app: AppModel, context: ModelContext, review: Bool = false) {
        self.problem = problem
        self.context = context
        self.app = app
        solutions = (try? store.solutions(problemID: problem.id)) ?? []
        figureURL = problem.figures.first.map(store.figureURL)
        var pixelSize: CGSize?
        var png: Data?
        if let u = figureURL, let img = PlatformImage(contentsOfFile: u.path) {
            pixelSize = img.size
            png = try? Data(contentsOf: u)
        }
        tutor = TutorSession(problem: problem, solutions: solutions, store: store, settings: app.settings,
                             reachability: app.reachability, figurePixelSize: pixelSize)
        tutor.figurePNG = png

        let pid = problem.id
        let existing = try? context.fetch(FetchDescriptor<TutorThread>(predicate: #Predicate { $0.problemID == pid })).first
        let thread = existing ?? {
            let t = TutorThread(problemID: pid)
            context.insert(t)
            return t
        }()
        tutor.attach(thread)
        tutor.onBoardChanged = { [weak self] _ in self?.aiTab = .board }
        if review {
            solutionsRevealed = true
            tutor.solutionsRevealed = true
            finishedAt = startedAt
        }
    }

    var elapsed: Double { (finishedAt ?? .now).timeIntervalSince(startedAt) }

    func page(showStatement: Bool = true, showSolutions: Bool = true) -> ProblemPage {
        ProblemPage.make(problem: problem, solutions: solutions, figureURL: figureURL, revealed: solutionsRevealed,
                         showStatement: showStatement, showSolutions: showSolutions)
    }

    /// Links inside the problem page: aime://explain/<i> asks the tutor about solution i.
    func handleLink(_ url: URL) {
        if url.scheme == "aime", url.host() == "explain", let i = Int(url.lastPathComponent) {
            explainSolution(i)
        }
    }

    func submit() {
        let v = AnswerChecker.check(answerText, against: problem)
        verdict = v
        switch v {
        case .correct:
            finish(verdict: "correct", correct: true)
            solutionsRevealed = true
            tutor.solutionsRevealed = true
        case .incorrect:
            record(verdict: "incorrect", correct: false, final: false)
        case .undetermined:
            break
        }
    }

    func revealSolutions() {
        solutionsRevealed = true
        tutor.solutionsRevealed = true
        if finishedAt == nil { finish(verdict: "revealed", correct: false) }
    }

    func askAIToJudge() {
        aiTab = .chat
        tutor.send("Is my answer \(answerText) equivalent to the official answer? Reply with \"EQUIVALENT\" or \"NOT EQUIVALENT\" on the first line, then one sentence. Don't reveal the official answer if mine is wrong.", mode: .checkWork)
    }

    func explainSolution(_ idx: Int) {
        aiTab = .chat
        tutor.send("Walk me through this solution step by step.", mode: .explainSolution, solutionIndex: idx)
    }

    func noteHintUsed() { hintsUsed = true }

    private func finish(verdict: String, correct: Bool) {
        finishedAt = .now
        record(verdict: verdict, correct: correct, final: true)
    }

    private func record(verdict: String, correct: Bool, final: Bool) {
        app?.recordAttempt(problem: problem, answer: answerText, verdict: verdict, correct: correct, seconds: elapsed,
                           usedHints: hintsUsed || !tutor.items.isEmpty, final: final, sessionID: sessionID)
    }
}
