import AIMECore
import SwiftData
import SwiftUI

// MARK: setup

struct MockSetupView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var usePast = false
    @State private var contests: [PastContest] = []
    @State private var contest: PastContest?
    @State private var sources: Set<String> = []  // empty = all
    @State private var unseenOnly = true
    @State private var split = true
    @State private var timeLimit: TimeInterval = MockExam.defaultTimeLimit
    @State private var error: String?

    private let sourceNames: [(String, String)] = [
        ("hf", "AIME & AMC 12"), ("hmmt", "HMMT"), ("pumac", "PUMaC"),
        ("smt", "SMT"), ("bmt", "BMT"), ("cmimc", "CMIMC"), ("mpfg", "Math Prize for Girls"), ("arml", "ARML"),
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Test", selection: $usePast) {
                        Text("Generated mock").tag(false)
                        Text("Real past AIME").tag(true)
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    Text(usePast
                         ? "All 15 problems of one real AIME, in order."
                         : "#1–5 at AIME 1–5 level, #6–10 at 6–10 level, #11–15 at 11–15 level, increasing within each group, mixed topics. Only problems with 000–999 answers.")
                }
                if usePast {
                    Picker("Contest", selection: $contest) {
                        ForEach(contests) { Text($0.title).tag(Optional($0)) }
                    }
                } else {
                    Section("Sources") {
                        ForEach(sourceNames, id: \.0) { s in
                            Toggle(s.1, isOn: Binding(
                                get: { sources.isEmpty || sources.contains(s.0) },
                                set: { on in
                                    var cur = sources.isEmpty ? Set(sourceNames.map(\.0)) : sources
                                    if on { cur.insert(s.0) } else { cur.remove(s.0) }
                                    sources = cur.count == sourceNames.count ? [] : cur
                                }))
                        }
                        Toggle("Only problems I haven't seen", isOn: $unseenOnly)
                    }
                }
                Section {
                    Picker("Format", selection: $split) {
                        Text("Two halves: 8 + 7, 90 min each, 10-min break").tag(true)
                        Text("One block: all 15").tag(false)
                    }
                    if !split {
                        Picker("Time limit", selection: $timeLimit) {
                            Text("3 hours").tag(3.0 * 3600)
                            Text("2 hours").tag(2.0 * 3600)
                            Text("90 minutes").tag(90.0 * 60)
                            Text("1 hour").tag(3600.0)
                        }
                    }
                } footer: {
                    Text(split
                         ? "Problems 1–8 in the first 90 minutes, a 10-minute break, then problems 9–15 in the second 90 minutes. Part 1 answers lock when it ends. You can finish a half early or skip the break."
                         : "The clock keeps running if you leave the app, like the real test. AI help unlocks after you submit.")
                }
                if let error {
                    Text(error).foregroundStyle(.red)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Mock AIME")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Start") { start() }.disabled(usePast && contest == nil)
                }
            }
            .onAppear {
                contests = (try? app.store?.pastContests()) ?? []
                contest = contests.first
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 520)
        #endif
    }

    private var format: MockFormat { split ? .split : .classic(seconds: timeLimit) }

    private func start() {
        do {
            if usePast, let c = contest {
                try app.startMock(.past(c), format: format)
            } else {
                try app.startMock(.generated(sources: sources, unseenOnly: unseenOnly), format: format)
            }
            dismiss()
        } catch MockExam.GenerateError.notEnough(let band, let have, let need) {
            error = "Not enough \(band.label) problems with these settings (\(have) of \(need)). Allow more sources or seen problems."
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: exam

struct MockExamView: View {
    @Bindable var session: MockSession
    @Environment(AppModel.self) private var app
    @State private var confirmSubmit = false

    var body: some View {
        if session.isFinished {
            MockResultsView(session: session)
        } else if case .breakTime(let after, let endsAt) = session.phase {
            breakScreen(after: after, endsAt: endsAt)
        } else {
            exam
        }
    }

    private func breakScreen(after part: Int, endsAt: Date) -> some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "cup.and.saucer").font(.system(size: 44)).foregroundStyle(.secondary)
            Text("Break").font(.largeTitle.bold())
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                Text(MockExam.clock(endsAt.timeIntervalSince(ctx.date)))
                    .font(.system(size: 40, weight: .semibold, design: .rounded).monospacedDigit())
                    .onChange(of: ctx.date) { session.tick() }
            }
            let next = session.test.format.problems(inPart: part + 1)
            Text("Part \(part + 1) is locked. Part \(part + 2) (problems \(next.lowerBound + 1)–\(next.upperBound)) starts when the break ends.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 420)
            Button("Start part \(part + 2) now") { session.skipBreak() }
                .buttonStyle(.borderedProminent)
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .padding()
    }

    private var exam: some View {
        VStack(spacing: 0) {
            topBar
            Divider()
            navigator
            Divider()
            HStack {
                Text("Problem \(session.index + 1)").font(.title2.bold())
                Spacer()
                Button {
                    session.toggleFlag()
                } label: {
                    Label(session.test.flagged[session.index] ? "Flagged" : "Flag",
                          systemImage: session.test.flagged[session.index] ? "flag.fill" : "flag")
                }
                .buttonStyle(.bordered)
                .tint(session.test.flagged[session.index] ? .orange : .secondary)
            }
            .padding(.horizontal)
            .padding(.top, 12)
            .frame(maxWidth: 860)
            // Statement, choices and figure scroll on their own; the answer bar stays put.
            MathWebView(content: .problem(examPage), scrollsInternally: true)
                .frame(maxWidth: 860)
            Divider()
            HStack(spacing: 12) {
                Button("Previous") { session.go(to: session.index - 1) }
                    .disabled(!session.openRange.contains(session.index - 1))
                    .keyboardShortcut(.leftArrow, modifiers: .command)
                answerField
                Button("Next") { session.go(to: session.index + 1) }
                    .disabled(!session.openRange.contains(session.index + 1))
                    .keyboardShortcut(.rightArrow, modifiers: .command)
            }
            .buttonStyle(.bordered)
            .padding(12)
            .frame(maxWidth: 860)
        }
        .confirmationDialog(session.isLastPart ? "Submit the test?" : "Finish this part early?", isPresented: $confirmSubmit) {
            if session.isLastPart {
                Button("Submit") { session.submit() }
            } else {
                Button("Finish part and start the break") { session.endCurrentPartEarly() }
            }
        } message: {
            if session.isLastPart {
                Text("\(session.answeredCount) of \(session.problems.count) answered. You can't change answers after submitting.")
            } else {
                Text("This part's answers lock and the 10-minute break starts.")
            }
        }
    }

    private var topBar: some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(session.test.title).font(.headline).lineLimit(1)
                if session.test.format.parts.count > 1, let p = session.currentPart {
                    Text("Part \(p + 1) of \(session.test.format.parts.count)").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                let left: TimeInterval = {
                    if case .part(_, let end) = session.phase { return end.timeIntervalSince(ctx.date) }
                    return 0
                }()
                Text(MockExam.clock(left))
                    .font(.title3.monospacedDigit().bold())
                    .foregroundStyle(left < 600 ? .red : .primary)
                    .onChange(of: ctx.date) { session.tick() }
            }
            Spacer()
            Text("\(session.answeredCount)/\(session.problems.count)").foregroundStyle(.secondary)
            Button(session.isLastPart ? "Submit" : "Finish part \((session.currentPart ?? 0) + 1)") { confirmSubmit = true }
                .buttonStyle(.borderedProminent)
            Menu {
                Button("Leave test (keeps running)") { app.closeMock() }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).fixedSize()
        }
        .padding(.horizontal).padding(.vertical, 10)
    }

    private var navigator: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(session.problems.indices, id: \.self) { i in
                    let answered = !session.test.answers[i].isEmpty
                    let open = session.openRange.contains(i)
                    Button { session.go(to: i) } label: {
                        Text("\(i + 1)").font(.callout.monospacedDigit().bold())
                            .frame(width: 34, height: 34)
                            .background(answered ? Color.accentColor.opacity(0.25) : Color.clear, in: Circle())
                            .overlay(Circle().stroke(i == session.index ? Color.accentColor : Color.secondary.opacity(0.4),
                                                     lineWidth: i == session.index ? 2.5 : 1))
                            .overlay(alignment: .topTrailing) {
                                if session.test.flagged[i] {
                                    Image(systemName: "flag.fill").font(.system(size: 9)).foregroundStyle(.orange)
                                }
                            }
                            .opacity(open ? 1 : 0.35)
                    }
                    .buttonStyle(.plain)
                    .disabled(!open)
                    .help(open ? "" : "Not in the current part")
                }
            }
            .padding(.horizontal).padding(.vertical, 8)
        }
    }

    /// One web view is reused for all 15 problems, so start each one at the top.
    private var examPage: ProblemPage {
        var page = ProblemPage.make(problem: session.current, solutions: [], figureURL: session.figureURLs[session.index],
                                    revealed: false, showSolutions: false)
        page.keepScroll = false
        return page
    }

    private var answerField: some View {
        HStack {
            TextField("000–999", text: $session.answer)
                .font(.title2.monospacedDigit())
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 160)
                #if os(iOS)
                .keyboardType(.numberPad)
                #endif
                .onSubmit { session.go(to: session.index + 1) }
            if !session.answer.isEmpty {
                Button("Clear") { session.answer = "" }.buttonStyle(.borderless)
            }
            Spacer()
            Label("AI help is off during the test", systemImage: "lock").font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: results

struct MockResultsView: View {
    @Bindable var session: MockSession
    @Environment(AppModel.self) private var app

    var body: some View {
        let t = session.test
        let used = (t.finished ?? .now).timeIntervalSince(t.started)
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading) {
                        Text(t.title).font(.headline)
                        Text("\(t.score)").font(.system(size: 56, weight: .bold, design: .rounded))
                        + Text(" / \(session.problems.count)").font(.title2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing) {
                        Text("Time used").font(.caption).foregroundStyle(.secondary)
                        Text(MockExam.clock(used)).font(.title3.monospacedDigit())
                    }
                }
                bandSummary
                Divider()
                ForEach(session.problems.indices, id: \.self) { i in
                    resultRow(i)
                    Divider()
                }
                HStack {
                    Button("Done") { app.closeMock() }.buttonStyle(.borderedProminent)
                    Spacer()
                    Text("Missed problems were added to your review queue.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding()
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
        }
    }

    private var bandSummary: some View {
        HStack(spacing: 12) {
            ForEach(Array(zip([0, 5, 10], Band.allCases)), id: \.0) { start, band in
                let n = session.test.correct.dropFirst(start).prefix(5).filter { $0 }.count
                VStack {
                    Text("\(n)/5").font(.title3.bold())
                    Text("#\(start + 1)–\(start + 5)").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(8)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityLabel("\(band.label): \(n) of 5")
            }
        }
    }

    private func resultRow(_ i: Int) -> some View {
        let t = session.test
        let p = session.problems[i]
        let ok = t.correct.indices.contains(i) && t.correct[i]
        return Button {
            let id = p.id
            app.closeMock()
            app.open(id: id, review: true)
        } label: {
            HStack {
                Text("\(i + 1)").font(.callout.monospacedDigit().bold()).frame(width: 28)
                Image(systemName: ok ? "checkmark.circle.fill" : (t.answers[i].isEmpty ? "minus.circle" : "xmark.circle.fill"))
                    .foregroundStyle(ok ? .green : (t.answers[i].isEmpty ? .secondary : .red))
                VStack(alignment: .leading) {
                    Text(p.title).font(.callout)
                    Text("You: \(t.answers[i].isEmpty ? "—" : t.answers[i]) · Answer: \(p.answer ?? "?")")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer()
                Text(MockExam.clock(t.secondsOnProblem[i])).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: sidebar section

struct MockSidebarSection: View {
    @Environment(AppModel.self) private var app
    @Query(sort: \MockTest.started, order: .reverse) private var tests: [MockTest]
    @Binding var showSetup: Bool

    var body: some View {
        Section("Mock AIME") {
            if let open = tests.first(where: { $0.finished == nil }) {
                Button { app.openMock(open) } label: { Label("Resume: \(open.title)", systemImage: "play.circle") }
            } else {
                Button { showSetup = true } label: { Label("New mock AIME…", systemImage: "timer") }
            }
            ForEach(tests.filter { $0.finished != nil }.prefix(6)) { t in
                Button { app.openMock(t) } label: {
                    HStack {
                        Text(t.title).lineLimit(1)
                        Spacer()
                        Text("\(t.score)/\(t.problemIDs.count)").monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }
}
