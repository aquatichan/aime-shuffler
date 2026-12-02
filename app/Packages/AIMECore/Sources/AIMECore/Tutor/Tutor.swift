import Foundation

public enum TutorMode: String, CaseIterable, Codable, Sendable {
    case chat
    case hint
    case checkWork
    case explainSolution
    case similar

    public var label: String {
        switch self {
        case .chat: "Chat"
        case .hint: "Hint"
        case .checkWork: "Check my work"
        case .explainSolution: "Explain a solution"
        case .similar: "Similar problem"
        }
    }
}

public enum HintRung: Int, CaseIterable, Codable, Sendable, Comparable {
    case nudge = 1, keyIdea, outline, fullSolution

    public var label: String {
        switch self {
        case .nudge: "Nudge"
        case .keyIdea: "Key idea"
        case .outline: "Outline"
        case .fullSolution: "Full solution"
        }
    }

    public var next: HintRung? { HintRung(rawValue: rawValue + 1) }
    public static func < (l: HintRung, r: HintRung) -> Bool { l.rawValue < r.rawValue }
}

/// Builds the system prompt and the per-problem context. The system prompt is
/// identical for every problem so the prompt cache prefix stays stable.
public enum Tutor {
    public static let systemPrompt = """
    You are a patient competition-math coach helping one student practice AIME-level problems in a study app.

    The app shows the problem and the published solutions in one column and you in the other. The student may not have read the solutions yet, so never quote or reveal a published solution or the final answer unless the student's current request allows it (see the hint level in each message).

    How to help:
    - Ask what the student has tried when that is unclear, then build on their approach instead of replacing it.
    - Prefer one precise question or observation over a long lecture.
    - Use LaTeX for math: $...$ inline, $$...$$ for display. Use short Markdown paragraphs.
    - When you check work, find the first incorrect step, quote it, and explain why it fails. Don't fix later steps.
    - Do arithmetic carefully; if a computation is long, say what you are computing.

    Hint levels, from least to most help:
    1. Nudge: a question or observation that points in a useful direction. No method named.
    2. Key idea: name the main idea or technique and why it applies. No computation.
    3. Outline: the steps of a solution, without the final numbers.
    4. Full solution: complete solution with the answer.
    Never go above the level the student asked for.

    Whiteboard: you can draw on the student's whiteboard with the board tools. Draw when a picture would help: mark equal sides, angles, auxiliary lines, or sketch a configuration. For a problem figure with Asymptote source, use coords "asy" with the source's coordinates. For a figure image without source, use "image01" (fractions of the image, origin top-left). For new sketches use "board" (the figure occupies x 0-600 starting at y 0; free space is to the right, x > 650). Give items short ids, and save a frame per step when you walk through several steps.

    You can search the local problem bank (search_bank) to suggest similar practice problems, and read any published solution (get_solution) when the student asks you to explain one.
    """

    /// The first user turn: problem statement, choices, figure sources and the
    /// official data the tutor needs (answer and solutions stay hidden from the student by instruction).
    public static func problemContext(_ p: Problem, solutions: [ProblemSolution], includeAnswer: Bool = true) -> String {
        var s = "PROBLEM (\(p.title))\n\n\(p.statement)\n"
        if !p.choices.isEmpty {
            s += "\nAnswer choices: " + p.choices.keys.sorted().map { "(\($0)) \(p.choices[$0]!)" }.joined(separator: "  ") + "\n"
        }
        for (i, a) in p.asy.enumerated() {
            s += "\nAsymptote source of figure \(i + 1) (use coords \"asy\" with these coordinates):\n```asy\n\(a)\n```\n"
        }
        if !p.figures.isEmpty, p.asy.isEmpty {
            s += "\nThe figure is attached as an image. Use coords \"image01\" to draw on it.\n"
        }
        if includeAnswer, let a = p.answer {
            s += "\nOFFICIAL ANSWER (for your reference only; do not reveal below hint level 4): \(a)\n"
        }
        for sol in solutions {
            s += "\nPUBLISHED SOLUTION \(sol.idx + 1)\(sol.author.map { " by \($0)" } ?? "") (do not reveal below hint level 4):\n\(sol.body)\n"
        }
        return s
    }

    /// Wraps the student's message with the mode and current hint level.
    public static func userTurn(_ text: String, mode: TutorMode, hintLevel: HintRung?, solutionsRevealed: Bool, solutionIndex: Int? = nil) -> String {
        var header: [String] = []
        let level = solutionsRevealed ? HintRung.fullSolution : (hintLevel ?? .nudge)
        switch mode {
        case .chat: header.append("[mode: chat; allowed hint level: \(level.rawValue) (\(level.label))]")
        case .hint: header.append("[mode: hint; give exactly a level-\(level.rawValue) hint (\(level.label))]")
        case .checkWork: header.append("[mode: check my work; allowed hint level: \(level.rawValue)]")
        case .explainSolution:
            let n = (solutionIndex ?? 0) + 1
            header.append("[mode: explain published solution \(n); the student has revealed the solutions, so you may discuss it fully]")
        case .similar: header.append("[mode: similar problem; use search_bank and suggest 2-3 problems with one line each on why they are similar. Don't reveal anything about the current problem's solution.]")
        }
        return header.joined(separator: " ") + "\n\n" + text
    }
}

/// Every AI service the tutor can talk to.
public enum AIProvider: String, Codable, Sendable, CaseIterable, Identifiable {
    case local, claude, openai, gemini, openrouter

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .local: "Local model"
        case .claude: "Claude"
        case .openai: "OpenAI"
        case .gemini: "Gemini"
        case .openrouter: "OpenRouter"
        }
    }

    public static let cloud: [AIProvider] = [.claude, .openai, .gemini, .openrouter]
    public var isCloud: Bool { self != .local }

    /// Claude uses the Anthropic Messages API; everything else speaks OpenAI-style chat completions.
    public var usesAnthropicAPI: Bool { self == .claude }

    /// Base URL of the OpenAI-compatible API (local comes from Settings).
    public var defaultBaseURL: URL? {
        switch self {
        case .openai: URL(string: "https://api.openai.com/v1")
        case .gemini: URL(string: "https://generativelanguage.googleapis.com/v1beta/openai")
        case .openrouter: URL(string: "https://openrouter.ai/api/v1")
        case .local, .claude: nil
        }
    }

    /// Keychain account for the API key. Claude keeps the name it already had.
    public var keyAccount: String {
        self == .claude ? "anthropic_api_key" : "\(rawValue)_api_key"
    }

    public var keyPage: URL? {
        switch self {
        case .claude: URL(string: "https://console.anthropic.com/settings/keys")
        case .openai: URL(string: "https://platform.openai.com/api-keys")
        case .gemini: URL(string: "https://aistudio.google.com/apikey")
        case .openrouter: URL(string: "https://openrouter.ai/keys")
        case .local: nil
        }
    }

    public var modelPlaceholder: String {
        switch self {
        case .openai: "e.g. a gpt- or o- model"
        case .gemini: "e.g. a gemini- model"
        case .openrouter: "e.g. vendor/model-name"
        case .claude, .local: "model name"
        }
    }

    /// Figures are sent as images to providers whose current models all read images.
    public var sendsImages: Bool { self == .openai || self == .gemini }

    public var extraHeaders: [String: String] {
        self == .openrouter ? ["X-Title": "AIME Shuffler"] : [:]
    }
}

/// What the user picked in Settings.
public enum ProviderChoice: String, Codable, Sendable, CaseIterable {
    case automatic, local, claude, openai, gemini, openrouter

    public var provider: AIProvider? { AIProvider(rawValue: rawValue) }
}

public enum ProviderRoute: Equatable, Sendable {
    case use(AIProvider)
    case unavailable(String)
}

public enum ProviderRouter {
    /// - configured: cloud providers that have an API key (and a model, where one is required).
    /// - fallback: the cloud provider Automatic uses when the local model isn't reachable.
    public static func route(preference: ProviderChoice, localReachable: Bool,
                             configured: Set<AIProvider>, fallback: AIProvider = .claude) -> ProviderRoute {
        switch preference {
        case .automatic:
            if localReachable { return .use(.local) }
            if configured.contains(fallback) { return .use(fallback) }
            if let any = AIProvider.cloud.first(where: configured.contains) { return .use(any) }
            return .unavailable("No local model reachable and no API key set. Add one in Settings.")
        default:
            let p = preference.provider!
            if p == .local {
                return localReachable ? .use(.local)
                    : .unavailable("The local model server isn't reachable. Check Wi-Fi, the SSH tunnel or Tailscale.")
            }
            return configured.contains(p) ? .use(p)
                : .unavailable("Add your \(p.displayName) API key\(p == .claude ? "" : " and model") in Settings.")
        }
    }
}
