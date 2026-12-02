import Foundation

/// Line-based Server-Sent Events parser. Feed it lines as they arrive
/// (`URLSession.bytes(for:).lines` in the app); it returns complete events.
public struct SSEParser: Sendable {
    public struct Event: Equatable, Sendable {
        public var event: String?
        public var data: String
    }

    private var eventName: String?
    private var dataLines: [String] = []

    public init() {}

    /// Returns an event when `line` ends one (blank line), else nil.
    public mutating func feed(_ rawLine: String) -> Event? {
        let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
        if line.isEmpty { return flush() }
        if line.hasPrefix(":") { return nil }  // comment / keep-alive
        let (field, value): (Substring, Substring)
        if let colon = line.firstIndex(of: ":") {
            field = line[..<colon]
            var v = line[line.index(after: colon)...]
            if v.first == " " { v = v.dropFirst() }
            value = v
        } else {
            field = Substring(line); value = ""
        }
        switch field {
        case "event": eventName = String(value)
        case "data": dataLines.append(String(value))
        default: break
        }
        return nil
    }

    /// For line sources that drop blank lines (Apple's `AsyncBytes.lines` does).
    /// Every `data:` line is treated as a complete event, which holds for the
    /// Anthropic and OpenAI-compatible streams (one JSON object per data line).
    public mutating func feedSkippingBlanks(_ rawLine: String) -> Event? {
        let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
        guard !line.isEmpty else { return flush() }
        _ = feed(line)
        return line.hasPrefix("data") ? flush() : nil
    }

    /// Call at end of stream; some servers omit the final blank line.
    public mutating func flush() -> Event? {
        defer { eventName = nil; dataLines = [] }
        guard !dataLines.isEmpty else { return nil }
        return Event(event: eventName, data: dataLines.joined(separator: "\n"))
    }

    /// Parse a whole SSE body (tests, fixtures).
    public static func parseAll(_ body: String) -> [Event] {
        var p = SSEParser()
        var out: [Event] = []
        for line in body.components(separatedBy: "\n") {
            if let e = p.feed(line) { out.append(e) }
        }
        if let e = p.flush() { out.append(e) }
        return out
    }
}
