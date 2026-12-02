import AIMECore
import Foundation
import Network

enum TransportError: LocalizedError {
    case http(Int, String)
    var errorDescription: String? {
        switch self {
        case .http(let code, let body): "HTTP \(code): \(body.prefix(400))"
        }
    }
}

/// Streams SSE events from a POST request.
enum SSETransport {
    static func events(for request: URLRequest) -> AsyncThrowingStream<SSEParser.Event, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        var body = ""
                        for try await line in bytes.lines { body += line; if body.count > 2000 { break } }
                        throw TransportError.http(http.statusCode, body)
                    }
                    var parser = SSEParser()
                    for try await line in bytes.lines {  // .lines drops blank lines
                        if let e = parser.feedSkippingBlanks(line) { continuation.yield(e) }
                    }
                    if let e = parser.flush() { continuation.yield(e) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Watches the network and probes the local model server (GET /models, 1.5 s timeout).
@Observable final class LocalReachability {
    private(set) var reachable = false
    private(set) var lastChecked: Date?
    private let monitor = NWPathMonitor()
    private var endpoint: () -> OpenAICompatible.Endpoint?

    init(endpoint: @escaping () -> OpenAICompatible.Endpoint?) {
        self.endpoint = endpoint
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { await self?.probe() }
        }
        monitor.start(queue: DispatchQueue(label: "aime.reachability"))
    }

    deinit { monitor.cancel() }

    @MainActor func probe() async {
        guard let ep = endpoint() else { reachable = false; return }
        var req = URLRequest(url: ep.modelsURL)
        req.timeoutInterval = 1.5
        if let k = ep.apiKey, !k.isEmpty { req.setValue("Bearer \(k)", forHTTPHeaderField: "authorization") }
        let ok: Bool
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            ok = (resp as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
        } catch {
            ok = false
        }
        reachable = ok
        lastChecked = .now
    }
}
