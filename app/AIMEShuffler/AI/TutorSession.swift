import AIMECore
import Foundation
import SwiftData

/// One row in the chat transcript UI.
struct ChatItem: Codable, Identifiable, Equatable {
    enum Role: String, Codable { case user, assistant, tool, notice }
    var id = UUID()
    var role: Role
    var text: String
    var thinking: String = ""
    var boardSnapshot: BoardState?  // board after this message's tool calls (tap to restore)
    var model: String?
}

/// Runs the conversation for the current problem: builds requests for the routed
/// provider, streams the reply, executes tool calls and loops until the model stops.
@MainActor @Observable final class TutorSession {
    let problem: Problem
    let solutions: [ProblemSolution]
    let store: ProblemStore
    let settings: AppSettings
    let reachability: LocalReachability

    var items: [ChatItem] = []
    var board: BoardState
    var isStreaming = false
    var activeTool: String?
    var hintLevel: HintRung = .nudge
    var solutionsRevealed = false
    var error: String?
    var routeLabel = ""

    /// Wire-format history: one for Claude's Messages API, one shared by every
    /// OpenAI-style provider (local, OpenAI, Gemini, OpenRouter use the same format).
    private var claudeHistory: [JSONValue] = []
    private var localHistory: [JSONValue] = []
    private var thread: TutorThread?
    private var task: Task<Void, Never>?
    var onBoardChanged: ((BoardState) -> Void)?
    var figurePNG: Data?
    /// Student ink (stroke JSON from BoardView), persisted with the thread.
    var inkData: Data? {
        didSet { thread?.inkData = inkData ?? Data(); thread?.updated = .now }
    }

    init(problem: Problem, solutions: [ProblemSolution], store: ProblemStore, settings: AppSettings,
         reachability: LocalReachability, figurePixelSize: CGSize?) {
        self.problem = problem
        self.solutions = solutions
        self.store = store
        self.settings = settings
        self.reachability = reachability
        if let s = figurePixelSize {
            board = BoardState.withFigure(pixelSize: BPoint(Double(s.width), Double(s.height)))
        } else {
            board = BoardState()
        }
    }

    // MARK: persistence

    func attach(_ thread: TutorThread) {
        self.thread = thread
        items = (try? JSONDecoder().decode([ChatItem].self, from: thread.displayJSON)) ?? []
        let hist = (try? JSONDecoder().decode([String: [JSONValue]].self, from: thread.historyJSON)) ?? [:]
        claudeHistory = hist["claude"] ?? []
        localHistory = hist["local"] ?? []
        if let b = try? JSONDecoder().decode(BoardState.self, from: thread.boardJSON) {
            board = b
        }
        inkData = thread.inkData.isEmpty ? nil : thread.inkData
    }

    private func save() {
        guard let thread else { return }
        thread.displayJSON = (try? JSONEncoder().encode(items)) ?? thread.displayJSON
        thread.historyJSON = (try? JSONEncoder().encode(["claude": claudeHistory, "local": localHistory])) ?? thread.historyJSON
        thread.boardJSON = (try? JSONEncoder().encode(board)) ?? thread.boardJSON
        thread.updated = .now
    }

    // MARK: routing

    var route: ProviderRoute {
        ProviderRouter.route(preference: settings.providerChoice, localReachable: reachability.reachable,
                             configured: settings.configuredProviders, fallback: settings.fallbackProvider)
    }

    // MARK: sending

    func send(_ text: String, mode: TutorMode, solutionIndex: Int? = nil) {
        guard !isStreaming else { return }
        let wrapped = Tutor.userTurn(text, mode: mode, hintLevel: hintLevel, solutionsRevealed: solutionsRevealed,
                                     solutionIndex: solutionIndex)
        let shown = mode == .chat ? text : "\(mode == .hint ? "Hint · \(hintLevel.label)" : mode.label)\(text.isEmpty ? "" : ": \(text)")"
        items.append(ChatItem(role: .user, text: shown))
        if mode == .hint, let next = hintLevel.next { hintLevel = next }

        task = Task { await run(userText: wrapped) }
    }

    func cancel() {
        task?.cancel()
        isStreaming = false
        activeTool = nil
    }

    private func run(userText: String) async {
        isStreaming = true
        error = nil
        defer { isStreaming = false; activeTool = nil; save() }

        switch route {
        case .unavailable(let why):
            items.append(ChatItem(role: .notice, text: why))
        case .use(.claude):
            routeLabel = settings.claudeModel.label
            claudeHistory.append(Anthropic.userMessage([Anthropic.text(userText)]))
            await loop(provider: .claude)
        case .use(let p):
            routeLabel = "\(p.displayName) · \(settings.model(for: p))"
            localHistory.append(OpenAICompatible.userMessage(userText))
            await loop(provider: p)
        }
    }

    private func problemContextBlocks() -> [JSONValue] {
        var blocks = [Anthropic.text(Tutor.problemContext(problem, solutions: solutions))]
        if let png = figurePNG { blocks.insert(Anthropic.image(pngBase64: png.base64EncodedString()), at: 0) }
        return blocks
    }

    private func loop(provider: AIProvider) async {
        var toolsEnabled = true
        for _ in 0..<8 {  // tool-use rounds per user message
            if Task.isCancelled { return }
            let tools = toolsEnabled ? TutorTools.all() : []
            let request: URLRequest
            switch provider {
            case .claude:
                let body = Anthropic.requestBody(model: settings.claudeModel, effort: settings.effort,
                                                 system: Tutor.systemPrompt, problemContext: problemContextBlocks(),
                                                 history: claudeHistory, tools: tools)
                request = Anthropic.urlRequest(apiKey: settings.anthropicKey ?? "", body: body)
            default:
                guard let ep = settings.endpoint(for: provider) else { return }
                let body = OpenAICompatible.requestBody(endpoint: ep, system: Tutor.systemPrompt,
                                                        problemContext: Tutor.problemContext(problem, solutions: solutions),
                                                        history: localHistory, tools: tools,
                                                        figurePNGBase64: provider.sendsImages ? figurePNG?.base64EncodedString() : nil)
                request = OpenAICompatible.urlRequest(endpoint: ep, body: body)
            }

            var reply = ChatItem(role: .assistant, text: "")
            items.append(reply)
            let idx = items.count - 1
            var turn: LLMTurn?
            var claudeAcc = Anthropic.StreamAccumulator()
            var localAcc = OpenAICompatible.StreamAccumulator()
            do {
                for try await e in SSETransport.events(for: request) {
                    let evs = provider == .claude ? claudeAcc.consume(e) : localAcc.consume(e)
                    for ev in evs {
                        switch ev {
                        case .started(let m): reply.model = m
                        case .textDelta(let t): reply.text += t
                        case .thinkingDelta(let t): reply.thinking += t
                        case .toolInputDelta(_, let name): activeTool = name
                        case .fallback(let from, let to):
                            items.insert(ChatItem(role: .notice, text: "\(from) declined; \(to) continued."), at: idx)
                        case .finished(let t): turn = t
                        case .failed(let m): error = m
                        }
                    }
                    if idx < items.count { items[items.count - 1] = reply }
                }
            } catch {
                self.error = error.localizedDescription
                // A local server that rejects `tools` gets one retry without them.
                if provider != .claude, toolsEnabled, "\(error)".contains("tool") {
                    toolsEnabled = false
                    items.removeLast()
                    items.append(ChatItem(role: .notice, text: "This model doesn't accept tools; whiteboard drawing is off for it."))
                    continue
                }
                return
            }
            if turn == nil, provider != .claude, !localAcc.done { turn = localAcc.turn() }  // server closed without [DONE]
            guard let turn else { return }
            items[items.count - 1] = reply

            switch provider {
            case .claude: claudeHistory.append(turn.historyMessage)
            default: localHistory.append(turn.historyMessage)
            }

            switch turn.stopReason {
            case .refusal(let cat, _):
                items.append(ChatItem(role: .notice, text: "The model declined this request\(cat.map { " (\($0))" } ?? ""). Try rephrasing."))
                return
            case .maxTokens:
                items.append(ChatItem(role: .notice, text: "The reply hit the length limit."))
                return
            case .toolUse where !turn.toolCalls.isEmpty:
                let results = await runTools(turn.toolCalls)
                var last = items[items.count - 1]
                last.boardSnapshot = board
                items[items.count - 1] = last
                switch provider {
                case .claude: claudeHistory.append(Anthropic.toolResults(results))
                default: localHistory += OpenAICompatible.toolResults(results)
                }
                continue
            case .pauseTurn:
                continue
            default:
                return
            }
        }
    }

    private func runTools(_ calls: [ToolCall]) async -> [(id: String, content: String, isError: Bool)] {
        var out: [(String, String, Bool)] = []
        for call in calls {
            activeTool = call.name
            if let r = TutorTools.runBoardTool(call, on: &board) {
                out.append((call.id, r.0, r.1))
                onBoardChanged?(board)
                continue
            }
            out.append(runBankTool(call))
        }
        return out.map { (id: $0.0, content: $0.1, isError: $0.2) }
    }

    private func runBankTool(_ call: ToolCall) -> (String, String, Bool) {
        guard let input = call.input else { return (call.id, "Invalid JSON input: \(call.rawInput.prefix(200))", true) }
        do {
            switch call.name {
            case TutorTools.searchBank:
                let q = try input.decode(TutorTools.SearchInput.self)
                let hits = try store.search(q.query, band: q.band, limit: min(max(q.limit, 1), 10))
                    .filter { $0.id != problem.id }
                let lines = hits.map { "\($0.id) | \($0.title) | \($0.band?.rawValue ?? "?") | \($0.statement.prefix(140))" }
                return (call.id, lines.isEmpty ? "No matches." : lines.joined(separator: "\n"), false)
            case TutorTools.getSolution:
                let q = try input.decode(TutorTools.SolutionInput.self)
                let sols = try store.solutions(problemID: q.problemID)
                guard q.index >= 0, q.index < sols.count else { return (call.id, "That problem has \(sols.count) solution(s).", true) }
                return (call.id, sols[q.index].body, false)
            default:
                return (call.id, "Unknown tool \(call.name)", true)
            }
        } catch {
            return (call.id, "Tool failed: \(error)", true)
        }
    }

    func restoreBoard(from item: ChatItem) {
        if let b = item.boardSnapshot { board = b; onBoardChanged?(b); save() }
    }

    func clearConversation() {
        items = []; claudeHistory = []; localHistory = []; hintLevel = .nudge
        board.items = []; board.frames = []; board.focused = nil
        save()
    }
}
