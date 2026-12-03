import AIMECore
import SwiftUI

/// Right column: AI chat and the whiteboard.
struct AIPane: View {
    @Bindable var practice: PracticeModel
    @Environment(AppModel.self) private var app
    var showTabs = true

    var body: some View {
        VStack(spacing: 0) {
            if showTabs {
                Picker("", selection: $practice.aiTab) {
                    ForEach(PracticeModel.AITab.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(8)
            }
            switch practice.aiTab {
            case .chat: ChatView(practice: practice)
            case .board: BoardView(session: practice.tutor, figureURL: practice.figureURL)
            }
        }
    }
}

struct ChatView: View {
    @Bindable var practice: PracticeModel
    @Environment(AppModel.self) private var app
    @State private var draft = ""

    private var tutor: TutorSession { practice.tutor }

    var body: some View {
        VStack(spacing: 0) {
            routeHeader
            Divider()
            if tutor.items.isEmpty {
                emptyState
            } else {
                MathWebView(content: .chat(tutor.items, streamingLast: tutor.isStreaming), scrollsInternally: true) { url in
                    // aime://board/<index>
                    if url.host() == "board", let i = Int(url.lastPathComponent), i < tutor.items.count {
                        tutor.restoreBoard(from: tutor.items[i])
                        practice.aiTab = .board
                    }
                }
            }
            if let e = tutor.error {
                Text(e).font(.caption).foregroundStyle(.red).padding(.horizontal).lineLimit(3)
            }
            quickActions
            inputBar
        }
    }

    private var routeHeader: some View {
        HStack(spacing: 6) {
            Circle().fill(dotColor).frame(width: 8, height: 8)
            Text(routeText).font(.caption).foregroundStyle(.secondary)
            Spacer()
            if let tool = tutor.activeTool {
                ProgressView().controlSize(.small)
                Text(tool.replacingOccurrences(of: "_", with: " ")).font(.caption).foregroundStyle(.secondary)
            }
            Menu {
                Button("Clear conversation", role: .destructive) { tutor.clearConversation() }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).fixedSize()
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
    }

    private var routeText: String {
        switch tutor.route {
        case .use(.claude): app.settings.claudeModel.label
        case .use(let p): "\(p.displayName) · \(app.settings.model(for: p))"
        case .unavailable(let why): why
        }
    }

    private var dotColor: Color {
        switch tutor.route {
        case .use(.local): .green
        case .use: .blue
        case .unavailable: .orange
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "sparkles").font(.largeTitle).foregroundStyle(.secondary)
            if case .unavailable = tutor.route {
                Text("The AI tutor needs a Claude API key or your own model server.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
                Button("Set up AI in Settings") { app.showSettings = true }
                    .buttonStyle(.borderedProminent)
            } else {
                Text("Ask for a hint, paste your work to check it,\nor ask the AI to mark up the diagram.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal)
        .frame(maxWidth: .infinity)
    }

    private var quickActions: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                Button("Hint · \(tutor.hintLevel.label)") {
                    practice.noteHintUsed()
                    tutor.send(draft, mode: .hint); draft = ""
                }
                Button("Check my work") { tutor.send(draft, mode: .checkWork); draft = "" }
                    .disabled(draft.isEmpty)
                Button("Mark up the diagram") {
                    tutor.send("Mark the key features of the figure on the whiteboard without solving the problem.", mode: .chat)
                }
                Button("Similar problems") { tutor.send("", mode: .similar) }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(tutor.isStreaming)
            .padding(.horizontal, 10)
        }
        .padding(.vertical, 6)
    }

    private var inputBar: some View {
        HStack(alignment: .bottom) {
            TextField("Message", text: $draft, axis: .vertical)
                .lineLimit(1...6)
                .textFieldStyle(.roundedBorder)
                .onSubmit(send)
            if tutor.isStreaming {
                Button { tutor.cancel() } label: { Image(systemName: "stop.circle.fill").font(.title2) }
            } else {
                Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(10)
    }

    private func send() {
        let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        tutor.send(t, mode: .chat)
        draft = ""
    }
}
