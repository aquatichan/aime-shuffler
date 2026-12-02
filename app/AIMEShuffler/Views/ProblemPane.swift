import AIMECore
import SwiftData
import SwiftUI

/// Left column: header, then the problem and its solutions as one scrolling page,
/// with the answer bar pinned at the bottom so it stays reachable on long solutions.
struct ProblemPane: View {
    @Bindable var practice: PracticeModel
    var showSolutionsInline = true

    private var problem: Problem { practice.problem }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal)
                .padding(.top, 12)
                .padding(.bottom, 6)
            MathWebView(content: .problem(practice.page(showSolutions: showSolutionsInline)),
                        scrollsInternally: true, onLink: practice.handleLink)
            Divider()
            AnswerBox(problem: problem, practice: practice)
                .padding(12)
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
                    if problem.flags.contains("unverified_answer") { Tag(text: "unverified answer") }
                }
            }
            Spacer()
            TimerLabel(start: practice.startedAt, stopped: practice.finishedAt)
        }
    }
}

/// Solutions on their own (iPhone's Solutions tab).
struct SolutionsPage: View {
    @Bindable var practice: PracticeModel

    var body: some View {
        VStack(spacing: 0) {
            MathWebView(content: .problem(practice.page(showStatement: false)),
                        scrollsInternally: true, onLink: practice.handleLink)
            if !practice.solutionsRevealed {
                Divider()
                Button("Reveal solutions") { practice.revealSolutions() }.padding(12)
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
                if !practice.solutionsRevealed {
                    Button("Reveal") { practice.revealSolutions() }
                        .help("Show the answer and solutions (⌘E)")
                }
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
