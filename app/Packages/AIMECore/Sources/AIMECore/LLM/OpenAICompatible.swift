import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// OpenAI-compatible chat completions, the API that Ollama, LM Studio, llama.cpp
/// server, vLLM and mlx-lm all expose. Used for the local model on the home lab.
public enum OpenAICompatible {
    public struct Endpoint: Codable, Equatable, Sendable {
        public var baseURL: URL  // e.g. http://192.168.1.20:11434/v1  or  http://127.0.0.1:18080/v1 via SSH tunnel
        public var model: String
        public var apiKey: String?  // most local servers ignore it
        public var extraHeaders: [String: String]

        public init(baseURL: URL, model: String, apiKey: String? = nil, extraHeaders: [String: String] = [:]) {
            self.baseURL = baseURL; self.model = model; self.apiKey = apiKey; self.extraHeaders = extraHeaders
        }

        /// A cloud provider's endpoint, or nil when the key or model is missing.
        public static func cloud(_ provider: AIProvider, apiKey: String?, model: String) -> Endpoint? {
            guard let base = provider.defaultBaseURL, let k = apiKey, !k.isEmpty, !model.isEmpty else { return nil }
            return Endpoint(baseURL: base, model: model, apiKey: k, extraHeaders: provider.extraHeaders)
        }

        public var chatURL: URL { baseURL.appendingPathComponent("chat/completions") }
        public var modelsURL: URL { baseURL.appendingPathComponent("models") }
    }

    public static func requestBody(
        endpoint: Endpoint,
        system: String,
        problemContext: String,
        history: [JSONValue],
        tools: [ToolSpec],
        figurePNGBase64: String? = nil,
        maxTokens: Int = 8192
    ) -> JSONValue {
        var messages: [JSONValue] = [
            ["role": "system", "content": .string(system + "\n\n" + problemContext)],
        ]
        if let png = figurePNGBase64 {
            messages.append(["role": "user", "content": [
                ["type": "text", "text": "This is the figure that goes with the problem."],
                ["type": "image_url", "image_url": ["url": .string("data:image/png;base64," + png)]],
            ]])
        }
        messages += history
        var body: [String: JSONValue] = [
            "model": .string(endpoint.model),
            "messages": .array(messages),
            "stream": true,
            "max_tokens": .number(Double(maxTokens)),
        ]
        if !tools.isEmpty {
            body["tools"] = .array(tools.map { t in
                ["type": "function", "function": ["name": .string(t.name), "description": .string(t.description), "parameters": t.inputSchema]]
            })
        }
        return .object(body)
    }

    public static func urlRequest(endpoint: Endpoint, body: JSONValue) -> URLRequest {
        var r = URLRequest(url: endpoint.chatURL)
        r.httpMethod = "POST"
        r.timeoutInterval = 600
        r.setValue("application/json", forHTTPHeaderField: "content-type")
        if let k = endpoint.apiKey, !k.isEmpty { r.setValue("Bearer \(k)", forHTTPHeaderField: "authorization") }
        for (h, v) in endpoint.extraHeaders { r.setValue(v, forHTTPHeaderField: h) }
        r.httpBody = body.encoded(sorted: true)
        return r
    }

    /// GET <base>/models, for the "Load models" button.
    public static func modelsRequest(endpoint: Endpoint) -> URLRequest {
        var r = URLRequest(url: endpoint.modelsURL)
        r.timeoutInterval = 20
        if let k = endpoint.apiKey, !k.isEmpty { r.setValue("Bearer \(k)", forHTTPHeaderField: "authorization") }
        for (h, v) in endpoint.extraHeaders { r.setValue(v, forHTTPHeaderField: h) }
        return r
    }

    /// Model ids from a /models response: OpenAI-style {"data":[{"id":…}]} (OpenAI, OpenRouter,
    /// Gemini's compatible endpoint, which prefixes ids with "models/"), or Ollama's {"models":[{"name":…}]}.
    public static func parseModelIDs(_ data: Data) -> [String] {
        guard let json = try? JSONValue.parse(data) else { return [] }
        let rows = json["data"]?.arrayValue ?? json["models"]?.arrayValue ?? []
        let ids = rows.compactMap { $0["id"]?.stringValue ?? $0["name"]?.stringValue }
            .map { $0.hasPrefix("models/") ? String($0.dropFirst("models/".count)) : $0 }
        return Array(Set(ids)).sorted()
    }

    public static func userMessage(_ text: String) -> JSONValue { ["role": "user", "content": .string(text)] }

    public static func toolResults(_ results: [(id: String, content: String, isError: Bool)]) -> [JSONValue] {
        results.map { ["role": "tool", "tool_call_id": .string($0.id), "content": .string($0.isError ? "ERROR: \($0.content)" : $0.content)] }
    }

    public struct StreamAccumulator {
        private var text = ""
        private var calls: [Int: (id: String, name: String, args: String)] = [:]
        private var finish: String?
        private var model: String?
        private var announced = Set<Int>()
        public private(set) var done = false

        public init() {}

        public mutating func consume(_ e: SSEParser.Event) -> [LLMEvent] {
            if e.data.trimmingCharacters(in: .whitespaces) == "[DONE]" {
                done = true
                return [.finished(turn())]
            }
            guard let json = try? JSONValue.parse(e.data) else { return [] }
            if let err = json["error"] { done = true; return [.failed(err["message"]?.stringValue ?? "\(err)")] }
            var out: [LLMEvent] = []
            if model == nil, let m = json["model"]?.stringValue { model = m; out.append(.started(model: m)) }
            guard let choice = json["choices"]?.arrayValue?.first else { return out }
            if let f = choice["finish_reason"]?.stringValue { finish = f }
            let d = choice["delta"]
            if let t = d?["content"]?.stringValue, !t.isEmpty { text += t; out.append(.textDelta(t)) }
            for key in ["reasoning_content", "reasoning"] {
                if let t = d?[key]?.stringValue, !t.isEmpty { out.append(.thinkingDelta(t)) }
            }
            for tc in d?["tool_calls"]?.arrayValue ?? [] {
                let i = tc["index"]?.intValue ?? 0
                var c = calls[i] ?? (id: "", name: "", args: "")
                if let id = tc["id"]?.stringValue, !id.isEmpty { c.id = id }
                if let n = tc["function"]?["name"]?.stringValue, !n.isEmpty { c.name = n }
                c.args += tc["function"]?["arguments"]?.stringValue ?? ""
                calls[i] = c
                if !c.name.isEmpty, !announced.contains(i) {
                    announced.insert(i)
                    out.append(.toolInputDelta(id: c.id, name: c.name))
                }
            }
            return out
        }

        public func turn() -> LLMTurn {
            let ordered = calls.keys.sorted().compactMap { calls[$0] }
            let toolCalls = ordered.enumerated().map { k, c in
                ToolCall(id: c.id.isEmpty ? "call_\(k)" : c.id, name: c.name,
                         input: try? JSONValue.parse(c.args.isEmpty ? "{}" : c.args), rawInput: c.args)
            }
            var msg: [String: JSONValue] = ["role": "assistant", "content": .string(text)]
            if !toolCalls.isEmpty {
                msg["tool_calls"] = .array(toolCalls.map { c in
                    ["id": .string(c.id), "type": "function", "function": ["name": .string(c.name), "arguments": .string(c.rawInput)]]
                })
            }
            let reason: StopReason = toolCalls.isEmpty ? StopReason.from(finish ?? "stop", details: nil) : .toolUse
            return LLMTurn(historyMessage: .object(msg), text: text, toolCalls: toolCalls, stopReason: reason, model: model, usage: nil)
        }
    }
}
