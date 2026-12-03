import AIMECore
import SwiftUI
import WebKit

/// Renders Markdown + LaTeX (or a chat transcript) with the bundled KaTeX page.
/// Reports its content height so it can sit inside a ScrollView.
struct MathWebView: View {
    enum Content: Equatable {
        case doc(String)
        case problem(ProblemPage)
        case chat([ChatItem], streamingLast: Bool)
    }

    var content: Content
    var scrollsInternally = false
    var onLink: ((URL) -> Void)? = nil
    @State private var height: CGFloat = 24

    var body: some View {
        WebViewRep(payload: payload, scrollsInternally: scrollsInternally, height: $height, onLink: onLink)
            .frame(height: scrollsInternally ? nil : height)
    }

    private var payload: String {
        let obj: [String: Any]
        switch content {
        case .problem(let page):
            let data = (try? JSONEncoder().encode(page)) ?? Data("{}".utf8)
            return String(decoding: data, as: UTF8.self)
        case .doc(let md):
            obj = ["kind": "doc", "markdown": md]
        case .chat(let items, let streaming):
            obj = [
                "kind": "chat", "scrollToEnd": true,
                "items": items.enumerated().map { i, it in
                    [
                        "role": it.role.rawValue, "text": it.text, "thinking": it.thinking,
                        "model": it.model ?? "", "board": it.boardSnapshot != nil,
                        "streaming": streaming && i == items.count - 1,
                    ] as [String: Any]
                },
            ]
        }
        let data = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}

@MainActor final class WebCoordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    var height: Binding<CGFloat>
    var onLink: ((URL) -> Void)?
    var ready = false
    var pending: String?
    var lastPayload: String?
    weak var webView: WKWebView?

    init(height: Binding<CGFloat>, onLink: ((URL) -> Void)?) {
        self.height = height
        self.onLink = onLink
    }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        switch message.name {
        case "height":
            if let h = message.body as? Double, abs(CGFloat(h) - height.wrappedValue) > 0.5 {
                DispatchQueue.main.async { self.height.wrappedValue = CGFloat(h) + 4 }
            }
        case "ready":
            ready = true
            if let p = pending { render(p) }
        default: break
        }
    }

    func render(_ payload: String) {
        guard payload != lastPayload else { return }
        guard ready, let webView else { pending = payload; return }
        lastPayload = payload
        pending = nil
        webView.evaluateJavaScript("window.render(\(payload))")
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        if action.navigationType == .linkActivated, let url = action.request.url {
            if url.scheme == "aime" { onLink?(url) } else { openExternally(url) }
            return .cancel
        }
        return .allow
    }

    private func openExternally(_ url: URL) {
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        UIApplication.shared.open(url)
        #endif
    }

    static func makeWebView(coordinator: WebCoordinator, scrolls: Bool) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.userContentController.add(coordinator, name: "height")
        cfg.userContentController.add(coordinator, name: "ready")
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.navigationDelegate = coordinator
        #if os(macOS)
        wv.setValue(false, forKey: "drawsBackground")
        #else
        wv.isOpaque = false
        wv.backgroundColor = .clear
        wv.scrollView.isScrollEnabled = scrolls
        wv.scrollView.backgroundColor = .clear
        #endif
        coordinator.webView = wv
        if let index = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "Resources/MathView")
            ?? Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "MathView") {
            wv.loadFileURL(index, allowingReadAccessTo: index.deletingLastPathComponent())
        }
        return wv
    }
}

#if os(macOS)
struct WebViewRep: NSViewRepresentable {
    var payload: String
    var scrollsInternally: Bool
    @Binding var height: CGFloat
    var onLink: ((URL) -> Void)?

    func makeCoordinator() -> WebCoordinator { WebCoordinator(height: $height, onLink: onLink) }
    func makeNSView(context: Context) -> WKWebView {
        WebCoordinator.makeWebView(coordinator: context.coordinator, scrolls: scrollsInternally)
    }
    func updateNSView(_ v: WKWebView, context: Context) {
        context.coordinator.onLink = onLink
        context.coordinator.render(payload)
    }
}
#else
struct WebViewRep: UIViewRepresentable {
    var payload: String
    var scrollsInternally: Bool
    @Binding var height: CGFloat
    var onLink: ((URL) -> Void)?

    func makeCoordinator() -> WebCoordinator { WebCoordinator(height: $height, onLink: onLink) }
    func makeUIView(context: Context) -> WKWebView {
        WebCoordinator.makeWebView(coordinator: context.coordinator, scrolls: scrollsInternally)
    }
    func updateUIView(_ v: WKWebView, context: Context) {
        context.coordinator.onLink = onLink
        context.coordinator.render(payload)
    }
}
#endif

/// Everything the left column shows, rendered as one scrolling page so long
/// solutions scroll naturally and wrap to the column width.
struct ProblemPage: Encodable, Equatable {
    struct Sol: Encodable, Equatable {
        var title: String
        var body: String
        var source: String?
        var ai = false
    }

    var kind = "problem"
    var statement: String
    var choices: [[String]]
    var figure: String?  // data: URL, so the page needs no file access
    var showStatement: Bool
    var showSolutions: Bool
    var revealed: Bool
    var answer: String?
    var solutions: [Sol]
    var aops: String?
    var attribution: String?
    var keepScroll = true

    static func make(problem p: Problem, solutions: [ProblemSolution], figureURL: URL?,
                     revealed: Bool, showStatement: Bool = true, showSolutions: Bool = true) -> ProblemPage {
        var answer: String?
        if let a = p.answer {
            if p.answerFormat == .choice {
                answer = "(\(a)) $\(p.choices[a] ?? "")$"
            } else {
                answer = a.components(separatedBy: " or ").map { "$\($0)$" }.joined(separator: " or ")
            }
        }
        let aops = ["AIME", "AMC 12", "AHSME"].contains(p.contest) && (p.sourceURL ?? "").contains("artofproblemsolving.com")
            ? p.sourceURL : nil
        return ProblemPage(
            statement: p.statement,
            choices: p.choices.keys.sorted().map { [$0, p.choices[$0]!] },
            figure: figureURL.flatMap(dataURL(for:)),
            showStatement: showStatement,
            showSolutions: showSolutions,
            revealed: revealed,
            answer: answer,
            solutions: solutions.map { s in
                s.isAIWritten
                    ? Sol(title: "AI-written solution", body: s.body, source: nil, ai: true)
                    : Sol(title: "Solution \(s.idx + 1)" + (s.author.map { " · \($0)" } ?? ""), body: s.body, source: s.sourceURL)
            },
            aops: aops,
            attribution: p.attribution
        )
    }

    private static var cache: [URL: String] = [:]

    static func dataURL(for url: URL) -> String? {
        if let hit = cache[url] { return hit }
        guard let d = try? Data(contentsOf: url) else { return nil }
        let s = "data:image/png;base64," + d.base64EncodedString()
        cache[url] = s
        return s
    }
}
