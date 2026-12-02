import AIMECore
import SwiftData
import SwiftUI

/// Left column: problem card (statement, figure, answer box, timer) above the solutions.
struct ProblemPane: View {
    let problem: Problem
    let solutions: [ProblemSolution]
    let figureURL: URL?
    @Bindable var practice: PracticeModel
    var showSolutionsInline = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                MathWebView(content: .doc(problem.statement))
                if let url = figureURL { FigureView(url: url) }
                if !problem.choices.isEmpty { choicesView }
                AnswerBox(problem: problem, practice: practice)
                if showSolutionsInline {
                    Divider()
                    SolutionsSection(problem: problem, solutions: solutions, practice: practice)
                }
            }
            .padding()
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(problem.title).font(.headline)
                HStack(spacing: 6) {
                    if let b = problem.band { Tag(text: b.label) }
                    ForEach(problem.topics, id: \.self) { Tag(text: $0) }
                    if problem.flags.contains("difficulty_prior") { Tag(text: "est. difficulty") }
                }
            }
            Spacer()
            TimerLabel(start: practice.startedAt, stopped: practice.finishedAt)
        }
    }

    private var choicesView: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(problem.choices.keys.sorted(), id: \.self) { k in
                HStack(alignment: .top) {
                    Text("(\(k))").bold().frame(width: 32, alignment: .leading)
                    MathWebView(content: .doc("$\(problem.choices[k]!)$"))
                }
            }
        }
    }
}

struct Tag: View {
    var text: String
    var body: some View {
        Text(text).font(.caption2).padding(.horizontal, 6).padding(.vertical, 2)
            .background(.quaternary, in: Capsule())
    }
}

struct TimerLabel: View {
    var start: Date
    var stopped: Date?
    var body: some View {
        if let stopped {
            Text(Duration.seconds(stopped.timeIntervalSince(start)).formatted(.time(pattern: .minuteSecond)))
                .monospacedDigit().foregroundStyle(.secondary)
        } else {
            Text(start, style: .timer).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}

struct FigureView: View {
    let url: URL
    var body: some View {
        if let img = PlatformImage(contentsOfFile: url.path) {
            Image(platformImage: img).resizable().scaledToFit().frame(maxHeight: 320)
                .frame(maxWidth: .infinity)
        }
    }
}

struct AnswerBox: View {
    let problem: Problem
    @Bindable var practice: PracticeModel
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField(placeholder, text: $practice.answerText)
                    .textFieldStyle(.roundedBorder)
                    .font(.title3.monospacedDigit())
                    .focused($focused)
                    .onSubmit { practice.submit() }
                    #if os(iOS)
                    .keyboardType(problem.answerFormat == .integer0to999 ? .numberPad : .default)
                    #endif
                    .disabled(practice.finishedAt != nil)
                Button("Submit") { practice.submit() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(practice.answerText.trimmingCharacters(in: .whitespaces).isEmpty || practice.finishedAt != nil)
            }
            if let v = practice.verdict {
                switch v {
                case .correct: Label("Correct", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                case .incorrect: Label("Not quite. You can try again or reveal the solutions.", systemImage: "xmark.circle.fill").foregroundStyle(.red)
                case .undetermined:
                    HStack {
                        Label("Can't check this form automatically.", systemImage: "questionmark.circle")
                        Button("Ask AI to judge") { practice.askAIToJudge() }
                    }.foregroundStyle(.orange)
                }
            }
        }
    }

    private var placeholder: String {
        switch problem.answerFormat {
        case .integer0to999: "Answer (000–999)"
        case .choice: "Letter or value"
        default: "Answer (LaTeX ok, e.g. \\frac{3}{7})"
        }
    }
}

struct SolutionsSection: View {
    let problem: Problem
    let solutions: [ProblemSolution]
    @Bindable var practice: PracticeModel

    private var aopsURL: URL? {
        guard ["AIME", "AMC 12", "AHSME"].contains(problem.contest),
              let s = problem.sourceURL, s.contains("artofproblemsolving.com") else { return nil }
        return URL(string: s)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Solutions").font(.headline)
                Spacer()
                if !practice.solutionsRevealed {
                    Button("Reveal") { practice.revealSolutions() }
                }
            }
            if practice.solutionsRevealed {
                if let a = problem.answer {
                    let shown = problem.answerFormat == .choice ? "(\(a)) $\(problem.choices[a] ?? "")$" : "$\(a)$"
                    MathWebView(content: .doc("**Answer:** \(shown)"))
                }
                if solutions.isEmpty {
                    Text("No written solution in the bank for this problem yet.").foregroundStyle(.secondary)
                }
                ForEach(solutions) { s in
                    DisclosureGroup {
                        MathWebView(content: .doc(s.body))
                        HStack {
                            Button("Explain this with AI") { practice.explainSolution(s.idx) }
                            Spacer()
                            if let u = s.sourceURL.flatMap(URL.init(string:)) { Link("Source", destination: u).font(.caption) }
                        }
                    } label: {
                        Text("Solution \(s.idx + 1)\(s.author.map { " · \($0)" } ?? "")")
                    }
                }
                if let aops = aopsURL {
                    // Opens in the browser: the full AoPS page has every solution and the figures.
                    Link(destination: aops) {
                        Label("More solutions on AoPS", systemImage: "arrow.up.right.square")
                    }
                }
                if let attr = problem.attribution {
                    Text(attr).font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("Hidden until you submit a correct answer or press Reveal.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

#if os(macOS)
typealias PlatformImage = NSImage
extension Image {
    init(platformImage: NSImage) { self.init(nsImage: platformImage) }
}
#else
typealias PlatformImage = UIImage
extension Image {
    init(platformImage: UIImage) { self.init(uiImage: platformImage) }
}
#endif
