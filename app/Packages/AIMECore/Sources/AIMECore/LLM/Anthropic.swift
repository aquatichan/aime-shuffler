import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Claude Messages API over raw HTTPS (there is no official Swift SDK).
/// Request shape follows the current API: anthropic-version 2026-10-21, adaptive thinking,
/// output_config.effort, streaming, strict tools with eager input streaming, and
/// server-side refusal fallbacks (`fallbacks: "default"`).
public enum Anthropic {
    public static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    public static let apiVersion = "2026-10-21"
    public static let fallbackBeta = "server-side-fallback-2026-07-01"

    public enum Model: String, CaseIterable, Codable, Sendable {
        case opus = "claude-opus-5-5"
        case sonnet = "claude-sonnet-5-5"
        case haiku = "claude-haiku-5-5"

        public var label: String {
            switch self {
            case .opus: "Claude Opus 5.5"
            case .sonnet: "Claude Sonnet 5.5"
            case .haiku: "Claude Haiku 5.5"
            }
        }
    }

    public enum Effort: String, CaseIterable, Codable, Sendable {
        case low, medium, high
        public var label: String {
            switch self {
            case .low: "Quick"
            case .medium: "Normal"
            case .high: "Deep"
            }
        }
    }

    /// Stable prefix (system + problem context) goes first so it is cached; the
    /// breakpoint sits on the last block of the problem context.
    public static func requestBody(
        model: Model,
        effort: Effort,
        system: String,
        problemContext: [JSONValue],
        history: [JSONValue],
        tools: [ToolSpec],
        maxTokens: Int = 32000
    ) -> JSONValue {
        var context = problemContext
        if var last = context.popLast()?.objectValue {
            last["cache_control"] = ["type": "ephemeral"]
            context.append(.object(last))
        }
        // The problem context is the first user turn's leading content.
        var messages: [JSONValue] = []
        if let first = history.first, first["role"]?.stringValue == "user" {
            let firstContent = first["content"]?.arrayValue ?? []
            messages.append(["role": "user", "content": .array(context + firstContent)])
            messages += history.dropFirst()
        } else {
            messages.append(["role": "user", "content": .array(context)])
            messages += history
        }

        var body: [String: JSONValue] = [
            "model": .string(model.rawValue),
            "max_tokens": .number(Double(maxTokens)),
            "stream": true,
            "system": [["type": "text", "text": .string(system)]],
            "thinking": ["type": "adaptive", "display": "summarized"],
            "output_config": ["effort": .string(effort.rawValue)],
            "messages": .array(messages),
            "fallbacks": "default",
        ]
        if !tools.isEmpty {
            body["tools"] = .array(tools.map { t in
                [
                    "name": .string(t.name),
                    "description": .string(t.description),
                    "input_schema": t.inputSchema,
                    "strict": true,
                    "eager_input_streaming": true,
                ]
            })
            body["tool_choice"] = ["type": "auto"]  // forced tool choice returns 400 on these models
        }
        return .object(body)
    }

    public static func urlRequest(apiKey: String, body: JSONValue) -> URLRequest {
        var r = URLRequest(url: endpoint)
        r.httpMethod = "POST"
        r.timeoutInterval = 600
        r.setValue("application/json", forHTTPHeaderField: "content-type")
        r.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        r.setValue(apiVersion, forHTTPHeaderField: "anthropic-version")
        r.setValue(fallbackBeta, forHTTPHeaderField: "anthropic-beta")
        r.httpBody = body.encoded(sorted: true)  // sorted keys keep the cached prefix byte-stable
        return r
    }

    // MARK: content helpers

    public static func text(_ s: String) -> JSONValue { ["type": "text", "text": .string(s)] }

    public static func image(pngBase64: String) -> JSONValue {
        ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": .string(pngBase64)]]
    }

    public static func userMessage(_ content: [JSONValue]) -> JSONValue {
        ["role": "user", "content": .array(content)]
    }

    public static func toolResults(_ results: [(id: String, content: String, isError: Bool)]) -> JSONValue {
        userMessage(results.map { r in
            ["type": "tool_result", "tool_use_id": .string(r.id), "content": .string(r.content), "is_error": .bool(r.isError)]
        })
    }

    // MARK: streaming

    /// Accumulates SSE events into content blocks and emits UI events.
    public struct StreamAccumulator {
        private var blocks: [Int: [String: JSONValue]] = [:]
        private var partialJSON: [Int: String] = [:]
        private var model: String?
        private var stopReason: String?
        private var stopDetails: JSONValue?
        private var usage: JSONValue?
        public private(set) var done = false

        public init() {}

        public mutating func consume(_ e: SSEParser.Event) -> [LLMEvent] {
            guard let json = try? JSONValue.parse(e.data), let type = json["type"]?.stringValue else { return [] }
            switch type {
            case "message_start":
                model = json["message"]?["model"]?.stringValue
                usage = json["message"]?["usage"]
                return model.map { [.started(model: $0)] } ?? []
            case "content_block_start":
                guard let i = json["index"]?.intValue, let b = json["content_block"]?.objectValue else { return [] }
                blocks[i] = b
                if b["type"]?.stringValue == "tool_use" {
                    partialJSON[i] = ""
                    return [.toolInputDelta(id: b["id"]?.stringValue ?? "", name: b["name"]?.stringValue ?? "")]
                }
                if b["type"]?.stringValue == "fallback" {
                    return [.fallback(from: b["from"]?["model"]?.stringValue ?? "?", to: b["to"]?["model"]?.stringValue ?? "?")]
                }
                return []
            case "content_block_delta":
                guard let i = json["index"]?.intValue, let d = json["delta"], var b = blocks[i] else { return [] }
                defer { blocks[i] = b }
                switch d["type"]?.stringValue {
                case "text_delta":
                    let t = d["text"]?.stringValue ?? ""
                    b["text"] = .string((b["text"]?.stringValue ?? "") + t)
                    return [.textDelta(t)]
                case "thinking_delta":
                    let t = d["thinking"]?.stringValue ?? ""
                    b["thinking"] = .string((b["thinking"]?.stringValue ?? "") + t)
                    return t.isEmpty ? [] : [.thinkingDelta(t)]
                case "signature_delta":
                    b["signature"] = .string((b["signature"]?.stringValue ?? "") + (d["signature"]?.stringValue ?? ""))
                    return []
                case "input_json_delta":
                    partialJSON[i, default: ""] += d["partial_json"]?.stringValue ?? ""
                    return []
                case "citations_delta":
                    if let c = d["citation"] {
                        b["citations"] = .array((b["citations"]?.arrayValue ?? []) + [c])
                    }
                    return []
                default:
                    return []
                }
            case "content_block_stop":
                guard let i = json["index"]?.intValue, var b = blocks[i] else { return [] }
                if b["type"]?.stringValue == "tool_use" {
                    let raw = partialJSON[i] ?? ""
                    // Strict parse: never trust a tolerant/truncated parse with eager streaming.
                    b["input"] = (try? JSONValue.parse(raw.isEmpty ? "{}" : raw)) ?? .null
                    b["_raw_input"] = .string(raw)
                    blocks[i] = b
                }
                return []
            case "message_delta":
                stopReason = json["delta"]?["stop_reason"]?.stringValue ?? stopReason
                if let sd = json["delta"]?["stop_details"], sd != .null { stopDetails = sd }
                if let u = json["usage"] { usage = u }
                return []
            case "message_stop":
                done = true
                return [.finished(finish())]
            case "error":
                done = true
                let msg = json["error"]?["message"]?.stringValue ?? "API error"
                return [.failed(msg)]
            default:
                return []  // ping and future events
            }
        }

        /// Builds the turn. Applies the fallback echo rule: blocks of model-internal types
        /// that come before the last `fallback` block are not sent back.
        public func finish() -> LLMTurn {
            let ordered = blocks.keys.sorted().compactMap { blocks[$0] }
            let lastFallback = ordered.lastIndex { $0["type"]?.stringValue == "fallback" }
            var history: [JSONValue] = []
            var calls: [ToolCall] = []
            var text = ""
            for (k, b0) in ordered.enumerated() {
                var b = b0
                let type = b["type"]?.stringValue ?? ""
                let raw = b.removeValue(forKey: "_raw_input")?.stringValue ?? ""
                if let lf = lastFallback, k < lf, !["text", "fallback", "server_tool_use", "web_search_tool_result"].contains(type) {
                    continue
                }
                if type == "tool_use" {
                    let input = b["input"] == .null ? nil : b["input"]
                    if input == nil { b["input"] = [:] }  // keep history valid; the error goes back as tool_result
                    calls.append(ToolCall(id: b["id"]?.stringValue ?? "", name: b["name"]?.stringValue ?? "", input: input, rawInput: raw))
                }
                if type == "text" { text += b["text"]?.stringValue ?? "" }
                history.append(.object(b))
            }
            return LLMTurn(
                historyMessage: ["role": "assistant", "content": .array(history)],
                text: text,
                toolCalls: calls,
                stopReason: StopReason.from(stopReason, details: stopDetails),
                model: model,
                usage: usage
            )
        }
    }
}
