import AIMECore
import SwiftUI
import WebKit

// THROWAWAY TEST for step 1 of docs/mathsets-launch-plan.md: can the app show AoPS pages in its
// own web view, trimmed to the problem, and keep them for offline use? Delete this file (and its
// row in Settings) once the real AoPS reader exists.

struct AoPSTestView: View {
    @Environment(AppModel.self) private var app
    @State private var model = AoPSTestModel()

    var body: some View {
        List {
            Section {
                Text("Loads 20 AIME problems from AoPS, one every few seconds, and saves each page on this device. When they're saved, turn Wi-Fi off and open them again.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button(model.running ? "Loading…" : "Load all 20") { model.loadAll() }
                        .disabled(model.running || model.items.isEmpty)
                    Spacer()
                    Button("Delete saved pages", role: .destructive) { model.clear() }
                        .disabled(model.running)
                }
                Text(model.summary).font(.caption.monospacedDigit())
            }
            Section("Problems") {
                ForEach(model.items) { item in
                    NavigationLink {
                        AoPSTestPage(item: item, model: model)
                    } label: {
                        HStack {
                            Image(systemName: item.state.symbol).foregroundStyle(item.state.color)
                            Text(item.title)
                            Spacer()
                            Text(item.state.label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
            }
        }
        .navigationTitle("AoPS offline test")
        .onAppear { model.setUp(store: app.store) }
    }
}

struct AoPSTestItem: Identifiable {
    enum State: Equatable {
        case notSaved, loading, saved(Int), blocked(String), failed(String)

        var label: String {
            switch self {
            case .notSaved: "not saved"
            case .loading: "loading…"
            case .saved(let bytes): "saved, \(bytes / 1024) KB"
            case .blocked(let why): "blocked: \(why)"
            case .failed(let why): "failed: \(why)"
            }
        }
        var symbol: String {
            switch self {
            case .notSaved: "circle"
            case .loading: "arrow.down.circle"
            case .saved: "checkmark.circle.fill"
            case .blocked: "hand.raised.fill"
            case .failed: "xmark.circle.fill"
            }
        }
        var color: Color {
            switch self {
            case .saved: .green
            case .blocked, .failed: .red
            default: .secondary
            }
        }
    }

    let id: String
    let title: String
    let url: URL
    var state: State = .notSaved
}

@MainActor @Observable final class AoPSTestModel {
    var items: [AoPSTestItem] = []
    var running = false

    static var folder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "AoPSTest")
    }

    static func file(_ id: String) -> URL { folder.appending(path: "\(id).webarchive") }

    var summary: String {
        let saved = items.filter { if case .saved = $0.state { true } else { false } }.count
        let blocked = items.filter { if case .blocked = $0.state { true } else { false } }.count
        let failed = items.filter { if case .failed = $0.state { true } else { false } }.count
        return "\(saved) saved · \(blocked) blocked · \(failed) failed · \(items.count) total"
    }

    /// 20 AIME problems spread across the years, half of them with a diagram.
    func setUp(store: ProblemStore?) {
        guard items.isEmpty, let all = try? store?.allProblems() else { return }
        let aime = all.filter { $0.contest == "AIME" && ($0.sourceURL ?? "").contains("artofproblemsolving.com") }
            .sorted { $0.id < $1.id }
        func spread(_ xs: [Problem], _ n: Int) -> [Problem] {
            guard xs.count > n else { return xs }
            return (0..<n).map { xs[$0 * xs.count / n] }
        }
        let withFigure = spread(aime.filter { !$0.asy.isEmpty }, 10)
        let rest = spread(aime.filter { $0.asy.isEmpty }, 20 - withFigure.count)
        items = (withFigure + rest).compactMap { p in
            guard let u = p.sourceURL.flatMap(URL.init(string:)) else { return nil }
            var it = AoPSTestItem(id: p.id, title: p.title, url: u)
            if let size = try? FileManager.default.attributesOfItem(atPath: Self.file(p.id).path)[.size] as? Int {
                it.state = .saved(size)
            }
            return it
        }
    }

    func clear() {
        try? FileManager.default.removeItem(at: Self.folder)
        for i in items.indices { items[i].state = .notSaved }
    }

    func loadAll() {
        running = true
        Task {
            try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
            for i in items.indices {
                if case .saved = items[i].state { continue }
                items[i].state = .loading
                items[i].state = await Self.fetch(items[i])
                try? await Task.sleep(for: .seconds(4))  // a person's pace, not a crawler's
            }
            running = false
        }
    }

    /// Loads the page in an off-screen web view, checks it's the real page, saves a web archive.
    static func fetch(_ item: AoPSTestItem) async -> AoPSTestItem.State {
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let waiter = LoadWaiter()
        web.navigationDelegate = waiter
        web.load(URLRequest(url: item.url))
        do {
            try await waiter.wait(seconds: 30)
        } catch {
            return .failed(error.localizedDescription)
        }
        try? await Task.sleep(for: .seconds(2))  // let the math images finish
        let check = (try? await web.evaluateJavaScript(
            "document.title + '|' + (document.querySelector('.mw-parser-output') ? 'content' : 'none')") as? String) ?? "|none"
        if check.localizedCaseInsensitiveContains("just a moment") || check.hasSuffix("|none") {
            return .blocked(String(check.split(separator: "|").first ?? "no content"))
        }
        let data: Data? = await withCheckedContinuation { cont in
            web.createWebArchiveData { result in cont.resume(returning: try? result.get()) }
        }
        guard let data else { return .failed("couldn't save the page") }
        do {
            try data.write(to: file(item.id))
            return .saved(data.count)
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}

/// Turns a WKWebView load into something to await.
@MainActor final class LoadWaiter: NSObject, WKNavigationDelegate {
    private var cont: CheckedContinuation<Void, Error>?
    private var done = false
    private var result: Result<Void, Error>?

    func wait(seconds: Double) async throws {
        if let result { return try result.get() }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            cont = c
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                self?.finish(.failure(URLError(.timedOut)))
            }
        }
    }

    private func finish(_ r: Result<Void, Error>) {
        guard !done else { return }
        done = true
        if let c = cont { cont = nil; c.resume(with: r) } else { result = r }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(.success(())) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(.failure(error)) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }
}

/// One problem: from the saved copy if there is one (works offline), otherwise live from AoPS
/// (so a bot check, if any, shows up and can be answered by hand).
struct AoPSTestPage: View {
    let item: AoPSTestItem
    let model: AoPSTestModel
    @State private var showSolutions = false

    private var archive: Data? { try? Data(contentsOf: AoPSTestModel.file(item.id)) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(archive != nil ? "Saved copy" : "Live from AoPS",
                      systemImage: archive != nil ? "internaldrive" : "globe")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Toggle("Solutions", isOn: $showSolutions).fixedSize()
            }
            .padding(.horizontal).padding(.vertical, 8)
            Divider()
            TrimmedAoPSWeb(url: item.url, archive: archive, showSolutions: showSolutions)
        }
        .navigationTitle(item.title)
    }
}

/// Keeps only the "Problem" section (and the "Solution" sections, hidden until asked for).
let aopsTrimScript = """
(function(show){
  var root = document.querySelector('.mw-parser-output');
  if (!root) return 'no content';
  if (!document.getElementById('ms-keep')) {
    var keep = document.createElement('div'); keep.id = 'ms-keep';
    var mode = null;
    Array.from(root.children).forEach(function(el){
      if (el.tagName === 'H2') {
        var t = (el.innerText || '').trim().toLowerCase();
        mode = t.indexOf('problem') === 0 ? 'p' : (t.indexOf('solution') === 0 ? 's' : null);
        if (mode === 's') { var h = el.cloneNode(true); h.classList.add('ms-sol'); keep.appendChild(h); }
        return;
      }
      if (el.id === 'toc' || el.classList.contains('toc')) return;
      if (mode === 'p') keep.appendChild(el.cloneNode(true));
      else if (mode === 's') { var c = el.cloneNode(true); c.classList.add('ms-sol'); keep.appendChild(c); }
    });
    document.body.innerHTML = '';
    document.body.appendChild(keep);
    var st = document.createElement('style');
    st.textContent = 'body{font:17px -apple-system,system-ui,sans-serif;margin:16px;line-height:1.5}'
      + 'img{max-width:100%;height:auto;vertical-align:middle}'
      + '.ms-sol{display:none} body.ms-show .ms-sol{display:block}'
      + '@media (prefers-color-scheme: dark){body{background:#111;color:#eee} img{filter:invert(1) hue-rotate(180deg)}}';
    document.head.appendChild(st);
  }
  document.body.classList.toggle('ms-show', show);
  return 'ok';
})
"""

#if os(macOS)
typealias TestWebRep = NSViewRepresentable
#else
typealias TestWebRep = UIViewRepresentable
#endif

struct TrimmedAoPSWeb: TestWebRep {
    let url: URL
    let archive: Data?
    let showSolutions: Bool

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        var showSolutions = false
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.evaluateJavaScript("\(aopsTrimScript)(\(showSolutions))")
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    private func make(_ context: Context) -> WKWebView {
        let web = WKWebView()
        web.navigationDelegate = context.coordinator
        context.coordinator.showSolutions = showSolutions
        if let archive {
            web.load(archive, mimeType: "application/x-webarchive", characterEncodingName: "utf-8", baseURL: url)
        } else {
            web.load(URLRequest(url: url))
        }
        return web
    }

    private func update(_ web: WKWebView, _ context: Context) {
        guard context.coordinator.showSolutions != showSolutions else { return }
        context.coordinator.showSolutions = showSolutions
        web.evaluateJavaScript("\(aopsTrimScript)(\(showSolutions))")
    }

    #if os(macOS)
    func makeNSView(context: Context) -> WKWebView { make(context) }
    func updateNSView(_ web: WKWebView, context: Context) { update(web, context) }
    #else
    func makeUIView(context: Context) -> WKWebView { make(context) }
    func updateUIView(_ web: WKWebView, context: Context) { update(web, context) }
    #endif
}
