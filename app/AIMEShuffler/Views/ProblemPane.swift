import AIMECore
import SwiftData
import SwiftUI

/// Left column: header, then the problem and its solutions as one scrolling page,
/// with the answer bar pinned at the bottom so it stays reachable on long solutions.
struct ProblemPane: View {
    @Bindable var practice: PracticeModel
    var showSolutionsInline = true
    @Environment(\.horizontalSizeClass) private var hSize

    private var problem: Problem { practice.problem }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, hSize == .compact ? 14 : 20)
                .padding(.top, hSize == .compact ? 8 : 14)
                .padding(.bottom, 4)
            MathWebView(content: .problem(practice.page(showSolutions: showSolutionsInline)),
                        scrollsInternally: true, onLink: practice.handleLink)
            AnswerBox(problem: problem, practice: practice)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(problem.title)
                    .font(hSize == .compact ? .headline : .title3.weight(.semibold))
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                TimerLabel(start: practice.startedAt, stopped: practice.finishedAt)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    DifficultyChip(problem: problem)
                    ForEach(problem.knownTopics, id: \.self) { TopicChip(topic: $0) }
                    if problem.flags.contains("unverified_answer") {
                        Tag(text: "Unverified answer", symbol: "exclamationmark.triangle", color: .orange)
                            .help("This answer comes from a single source and hasn't been cross-checked.")
                    }
                }
            }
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
    var symbol: String? = nil
    var color: Color = .secondary

    var body: some View {
        HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol).imageScale(.small) }
            Text(text)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(color == .secondary ? Color.secondary : color)
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(color.opacity(color == .secondary ? 0.12 : 0.14), in: Capsule())
        .fixedSize()
    }
}

extension MathTopic {
    var color: Color {
        switch self {
        case .algebra: .blue
        case .numberTheory: .purple
        case .combinatorics: .orange
        case .geometry: .green
        }
    }

    var symbol: String {
        switch self {
        case .algebra: "x.squareroot"
        case .numberTheory: "number"
        case .combinatorics: "square.grid.3x3"
        case .geometry: "triangle"
        }
    }
}

struct TopicChip: View {
    let topic: MathTopic
    var body: some View { Tag(text: topic.rawValue, symbol: topic.symbol, color: topic.color) }
}

/// "AIME 6–10" for real AIME/AMC problems; "≈ AIME #8" with how it was judged for tournament problems.
struct DifficultyChip: View {
    let problem: Problem

    var body: some View {
        if let band = problem.band {
            switch problem.difficultySource {
            case .contestPosition:
                Tag(text: band.label, symbol: "chart.bar", color: band.color)
                    .help(DifficultySource.contestPosition.explanation)
            case .aiRated:
                Tag(text: "≈ AIME #\(problem.aimePosition ?? 0)", symbol: "sparkles", color: band.color)
                    .help(DifficultySource.aiRated.explanation)
            case .roundPosition:
                Tag(text: "\(band.label), estimated", symbol: "questionmark.circle", color: .secondary)
                    .help(DifficultySource.roundPosition.explanation)
            }
        }
    }
}

extension Band {
    var color: Color {
        switch self {
        case .a1: .teal
        case .a2: .indigo
        case .a3: .pink
        }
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

/// The bar under the problem: answer field, Submit, Reveal, and the verdict.
struct AnswerBox: View {
    let problem: Problem
    @Bindable var practice: PracticeModel
    @Environment(AppModel.self) private var app
    @FocusState private var focused: Bool

    private var canSubmit: Bool {
        !practice.answerText.trimmingCharacters(in: .whitespaces).isEmpty && practice.finishedAt == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let v = practice.verdict {
                VerdictBanner(verdict: v, askAI: practice.askAIToJudge)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            HStack(spacing: 8) {
                TextField(placeholder, text: $practice.answerText)
                    .textFieldStyle(.plain)
                    .font(.title3.monospacedDigit())
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(focused ? Color.accentColor.opacity(0.6) : .clear))
                    .focused($focused)
                    .onSubmit(submit)
                    #if os(iOS)
                    .keyboardType(problem.answerFormat == .integer0to999 ? .numberPad : .default)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    #endif
                    .disabled(practice.finishedAt != nil)
                if practice.finishedAt != nil {
                    // Done with this one: the next problem is the obvious move.
                    Button { app.shuffle() } label: {
                        Label("Next problem", systemImage: "arrow.right").fontWeight(.semibold)
                    }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                } else {
                    Button(action: submit) {
                        Text("Submit").fontWeight(.semibold).padding(.horizontal, 4)
                    }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!canSubmit)
                }
                if !practice.solutionsRevealed {
                    Button { practice.revealSolutions() } label: {
                        Label("Reveal", systemImage: "eye")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .help("Show the answer and solutions (⌘E)")
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
        .animation(.snappy, value: practice.verdict)
        .sensoryFeedback(trigger: practice.verdict) { _, new in
            if new == .correct { return SensoryFeedback.success }
            if new == .incorrect { return SensoryFeedback.error }
            return nil
        }
        .onChange(of: practice.answerText) { _, _ in
            // A new guess clears the old "not quite".
            if practice.verdict == .incorrect { practice.verdict = nil }
        }
        #if os(iOS)
        .toolbar {
            // The number pad has no return key: give it Submit and a way to close it.
            ToolbarItemGroup(placement: .keyboard) {
                Button("Hide") { focused = false }
                Spacer()
                Button("Submit", action: submit).fontWeight(.semibold).disabled(!canSubmit)
            }
        }
        #endif
    }

    private func submit() {
        guard canSubmit else { return }
        practice.submit()
        if practice.verdict == .correct { focused = false }
    }

    private var placeholder: String {
        switch problem.answerFormat {
        case .integer0to999: "Answer, 000–999"
        case .choice: "Letter or value"
        default: "Answer (LaTeX ok, e.g. \\frac{3}{7})"
        }
    }
}

struct VerdictBanner: View {
    let verdict: AnswerVerdict
    var askAI: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.title3)
                .symbolEffect(.bounce, value: verdict)
            Text(message).font(.callout.weight(.medium))
            Spacer(minLength: 0)
            if verdict == .undetermined {
                Button("Ask AI to judge", action: askAI).buttonStyle(.bordered).controlSize(.small)
            }
        }
        .foregroundStyle(color)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }

    private var symbol: String {
        switch verdict {
        case .correct: "checkmark.circle.fill"
        case .incorrect: "xmark.circle.fill"
        case .undetermined: "questionmark.circle.fill"
        }
    }

    private var message: String {
        switch verdict {
        case .correct: "Correct! Solutions are open."
        case .incorrect: "Not quite. Try again, or reveal the solutions."
        case .undetermined: "This answer form can't be checked automatically."
        }
    }

    private var color: Color {
        switch verdict {
        case .correct: .green
        case .incorrect: .red
        case .undetermined: .orange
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
