import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Provider-neutral streaming events shown in the chat UI.
public enum LLMEvent: Equatable, Sendable {
    case started(model: String)
    case textDelta(String)
    case thinkingDelta(String)  // summarized reasoning (Claude) or reasoning_content (local servers)
    case toolInputDelta(id: String, name: String)  // a tool call is being written
    case fallback(from: String, to: String)  // Claude server-side fallback switched models
    case finished(LLMTurn)
    case failed(String)
}

/// One completed assistant turn.
public struct LLMTurn: Equatable, Sendable {
    /// Content to append to the conversation history, in the provider's own wire format.
    public var historyMessage: JSONValue
    public var text: String
    public var toolCalls: [ToolCall]
    public var stopReason: StopReason
    public var model: String?
    public var usage: JSONValue?

    public init(historyMessage: JSONValue, text: String, toolCalls: [ToolCall], stopReason: StopReason, model: String?, usage: JSONValue?) {
        self.historyMessage = historyMessage; self.text = text; self.toolCalls = toolCalls
        self.stopReason = stopReason; self.model = model; self.usage = usage
    }
}

public struct ToolCall: Equatable, Sendable {
    public var id: String
    public var name: String
    /// nil when the streamed JSON could not be parsed (send `rawInput` back as an error result).
    public var input: JSONValue?
    public var rawInput: String

    public init(id: String, name: String, input: JSONValue?, rawInput: String) {
        self.id = id; self.name = name; self.input = input; self.rawInput = rawInput
    }
}

public enum StopReason: Equatable, Sendable {
    case endTurn
    case toolUse
    case maxTokens
    case refusal(category: String?, explanation: String?)
    case pauseTurn
    case other(String)

    /// Tool calls from this turn are safe to run only on a clean tool_use stop.
    public var allowsToolExecution: Bool { self == .toolUse }

    static func from(_ s: String?, details: JSONValue?) -> StopReason {
        switch s {
        case "end_turn", "stop", "stop_sequence": return .endTurn
        case "tool_use", "tool_calls": return .toolUse
        case "max_tokens", "length": return .maxTokens
        case "pause_turn": return .pauseTurn
        case "refusal", "content_filter":
            return .refusal(category: details?["category"]?.stringValue, explanation: details?["explanation"]?.stringValue)
        case let other?: return .other(other)
        case nil: return .other("none")
        }
    }
}

/// A tool the model may call. `inputSchema` is a strict JSON Schema
/// (additionalProperties false, every property required).
public struct ToolSpec: Sendable {
    public var name: String
    public var description: String
    public var inputSchema: JSONValue

    public init(name: String, description: String, inputSchema: JSONValue) {
        self.name = name; self.description = description; self.inputSchema = inputSchema
    }
}

/// Provider-neutral conversation message built by the app.
public enum ChatInput: Sendable {
    case userText(String)
    case userImage(pngBase64: String)
    case toolResults([(id: String, content: String, isError: Bool)])
}

/// Implemented in the app target with URLSession (streaming bytes isn't available on Linux Foundation).
public protocol LLMProvider: Sendable {
    var displayName: String { get }
    var supportsTools: Bool { get }
    func stream(_ request: URLRequest) -> AsyncThrowingStream<String, Error>  // raw response lines
}
