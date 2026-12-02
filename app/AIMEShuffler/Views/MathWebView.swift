import SwiftUI
import WebKit

/// Renders Markdown + LaTeX (or a chat transcript) with the bundled KaTeX page.
/// Reports its content height so it can sit inside a ScrollView.
struct MathWebView: View {
    enum Content: Equatable {
        case doc(String)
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
