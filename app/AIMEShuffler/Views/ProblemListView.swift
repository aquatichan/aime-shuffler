import AIMECore
import SwiftData
import SwiftUI

/// Every problem in the bank with one status each; click one for its full attempt history.
struct ProblemListView: View {
    @Environment(AppModel.self) private var app
    @Query(sort: \Attempt.date) private var attempts: [Attempt]
    @State private var problems: [Problem] = []
    @State private var search = ""
    @State private var statusFilter: ProblemStatus?
    @State private var contestFilter: String?
    @State private var topicFilter: MathTopic?
    @State private var path: [String] = []

    var body: some View {
        let byProblem = Dictionary(grouping: attempts, by: \.problemID)
        let statuses = byProblem.mapValues { ProblemStatus.compute($0.map(\.record)) }
        let rows = filtered(statuses: statuses)

        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                summary(statuses: statuses)
                Divider()
                List(rows) { p in
                    // Tap a problem to open it; the clock button shows its attempts.
                    HStack(spacing: 6) {
                        Button { openProblem(p.id) } label: {
                            ProblemRow(problem: p, status: statuses[p.id] ?? .unattempted, attempts: byProblem[p.id] ?? [])
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.primary)
                        Button { path.append(p.id) } label: {
                            Image(systemName: "clock.arrow.circlepath").imageScale(.medium)
                        }
                        .buttonStyle(.borderless)
                        .help("Attempt history")
                        .accessibilityLabel("Attempt history")
                    }
                }
                .listStyle(.inset)
                .overlay {
                    if rows.isEmpty { ContentUnavailableView.search(text: search) }
                }
            }
            .navigationTitle("All problems")
            .navigationDestination(for: String.self) { id in
                if let p = problems.first(where: { $0.id == id }) {
                    AttemptHistoryView(problem: p, attempts: byProblem[id] ?? [], onOpen: { openProblem(id) })
                }
            }
            .searchable(text: $search, prompt: "Search id or title, e.g. aime-2019-I")
            .toolbar {
                ToolbarItem {
                    Picker("Topic", selection: $topicFilter) {
                        Text("All topics").tag(MathTopic?.none)
                        ForEach(MathTopic.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                    }
                }
                ToolbarItem {
                    Picker("Contest", selection: $contestFilter) {
                        Text("All contests").tag(String?.none)
                        ForEach(Array(Set(problems.map(\.contest))).sorted(), id: \.self) { Text($0).tag(Optional($0)) }
                    }
                }
            }
        }
        .task { problems = (try? app.store?.allProblems()) ?? [] }
    }

    /// Leave the list (and any history page pushed on it) and show the problem.
    private func openProblem(_ id: String) {
        path.removeAll()
        app.open(id: id)
    }

    private func filtered(statuses: [String: ProblemStatus]) -> [Problem] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return problems.filter { p in
            (statusFilter == nil || (statuses[p.id] ?? .unattempted) == statusFilter)
                && (contestFilter == nil || p.contest == contestFilter)
                && (topicFilter == nil || p.knownTopics.contains(topicFilter!))
                && (q.isEmpty || p.id.lowercased().contains(q) || p.title.lowercased().contains(q))
        }
    }

    /// Status counts; each one is a filter button.
    private func summary(statuses: [String: ProblemStatus]) -> some View {
        let counts = Dictionary(grouping: problems, by: { statuses[$0.id] ?? .unattempted }).mapValues(\.count)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                FilterChip(title: "All", count: problems.count, color: .secondary, selected: statusFilter == nil) {
                    statusFilter = nil
                }
                ForEach(ProblemStatus.allCases, id: \.self) { s in
                    FilterChip(title: s.label, count: counts[s] ?? 0, color: s.color, selected: statusFilter == s) {
                        statusFilter = statusFilter == s ? nil : s
                    }
                    .help(s.explanation)
                }
            }
            .padding(.horizontal).padding(.vertical, 8)
        }
    }
}

private struct FilterChip: View {
    var title: String
    var count: Int
    var color: Color
    var selected: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(title)
                Text("\(count)").monospacedDigit().foregroundStyle(.secondary)
            }
            .font(.callout)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(selected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.08), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct ProblemRow: View {
    let problem: Problem
    let status: ProblemStatus
    let attempts: [Attempt]

    var body: some View {
        HStack(spacing: 10) {
            StatusBadge(status: status)
            VStack(alignment: .leading, spacing: 1) {
                Text(problem.id).font(.callout.monospaced())
                Text(problem.title).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 4) {
                ForEach(problem.knownTopics, id: \.self) { t in
                    Image(systemName: t.symbol).foregroundStyle(t.color).help(t.rawValue)
                }
            }
            .font(.caption)
            if let b = problem.band {
                Text(problem.difficultySource == .aiRated ? "≈ #\(problem.aimePosition ?? 0)" : b.label)
                    .font(.caption.monospacedDigit()).foregroundStyle(b.color)
                    .frame(minWidth: 64, alignment: .trailing)
            }
            if let last = attempts.last {
                VStack(alignment: .trailing, spacing: 1) {
                    Text("\(attempts.count) attempt\(attempts.count == 1 ? "" : "s")").font(.caption)
                    Text(ISOTime.string(last.date)).font(.caption2.monospaced()).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

struct StatusBadge: View {
    let status: ProblemStatus

    var body: some View {
        Image(systemName: status.symbol)
            .foregroundStyle(status.color)
            .font(.body.weight(.semibold))
            .frame(width: 22)
            .accessibilityLabel(status.label)
            .help(status.label)
    }
}

/// Every attempt at one problem, oldest first, grouped by session.
struct AttemptHistoryView: View {
    @Environment(AppModel.self) private var app
    let problem: Problem
    let attempts: [Attempt]
    var onOpen: (() -> Void)? = nil

    var body: some View {
        let status = ProblemStatus.compute(attempts.map(\.record))
        let sessions = sessionOrder()
        List {
            Section {
                HStack {
                    StatusBadge(status: status)
                    VStack(alignment: .leading) {
                        Text(status.label).font(.headline)
                        Text(status.explanation).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Open problem") { if let onOpen { onOpen() } else { app.open(id: problem.id) } }.buttonStyle(.borderedProminent)
                }
                if let a = problem.answer { LabeledContent("Official answer", value: a) }
            }
            if attempts.isEmpty {
                Text("No attempts yet.").foregroundStyle(.secondary)
            }
            ForEach(Array(sessions.enumerated()), id: \.element) { k, session in
                Section(sessionTitle(session, number: k + 1)) {
                    ForEach(attempts.filter { $0.sessionID == session }) { a in
                        AttemptRow(attempt: a)
                    }
                }
            }
        }
        .navigationTitle(problem.title)
    }

    /// Session ids in the order they started.
    private func sessionOrder() -> [String] {
        var seen: [String] = []
        for a in attempts.sorted(by: { $0.date < $1.date }) where !seen.contains(a.sessionID) { seen.append(a.sessionID) }
        return seen
    }

    private func sessionTitle(_ id: String, number: Int) -> String {
        let kind = id.hasPrefix("mock-") ? "Mock AIME" : id.isEmpty ? "Earlier attempts" : "Practice"
        return "Session \(number) · \(kind)"
    }
}

private struct AttemptRow: View {
    let attempt: Attempt

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: attempt.isCorrect ? "checkmark.circle.fill" : verdictSymbol)
                .foregroundStyle(attempt.isCorrect ? .green : .red)
            VStack(alignment: .leading, spacing: 2) {
                Text(ISOTime.string(attempt.date)).font(.callout.monospaced()).textSelection(.enabled)
                HStack(spacing: 8) {
                    Text(verdictText)
                    if !attempt.answer.isEmpty { Text("answered \(attempt.answer)").monospacedDigit() }
                    Text(MockExam.clock(attempt.seconds)).monospacedDigit()
                    if attempt.usedHints { Text("used AI help") }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var verdictSymbol: String {
        attempt.verdict == "revealed" ? "eye.circle.fill" : attempt.verdict == "blank" ? "minus.circle.fill" : "xmark.circle.fill"
    }

    private var verdictText: String {
        switch attempt.verdict {
        case "correct": "Correct"
        case "ai_correct": "Correct (AI-judged)"
        case "revealed": "Revealed the solution"
        case "blank": "Left blank"
        case "ai_incorrect": "Incorrect (AI-judged)"
        default: "Incorrect"
        }
    }
}

extension Attempt {
    var record: AttemptRecord {
        // Attempts saved before sessions existed each count as their own session.
        AttemptRecord(session: sessionID.isEmpty ? "legacy-\(date.timeIntervalSince1970)" : sessionID,
                      date: date, correct: isCorrect)
    }
}

extension ProblemStatus {
    var color: Color {
        switch self {
        case .unattempted: .secondary
        case .correct: .green
        case .incorrect: .red
        case .reattempted: .blue
        case .hole: .orange
        }
    }

    var symbol: String {
        switch self {
        case .unattempted: "circle"
        case .correct: "checkmark.circle.fill"
        case .incorrect: "xmark.circle.fill"
        case .reattempted: "arrow.uturn.backward.circle.fill"
        case .hole: "exclamationmark.circle.fill"
        }
    }
}
