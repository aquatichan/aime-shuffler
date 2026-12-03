import AIMECore
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @State private var showSettings = false
    @State private var showImporter = false
    @State private var showMockSetup = false
    @AppStorage("aiPanelVisible") private var aiPanelVisible = true
    @State private var sidebar: NavigationSplitViewVisibility = .automatic

    var body: some View {
        NavigationSplitView(columnVisibility: $sidebar) {
            FilterSidebar(showSettings: $showSettings, showImporter: $showImporter, showMockSetup: $showMockSetup)
                .navigationSplitViewColumnWidth(min: 180, ideal: 250, max: 420)
        } detail: {
            Group {
                if let err = app.storeError {
                    ContentUnavailableView {
                        Label("No problem bank", systemImage: "tray")
                    } description: {
                        Text(err)
                    } actions: {
                        Button("Import problems.sqlite…") { showImporter = true }
                    }
                } else if app.screen == .problems {
                    ProblemListView()
                } else if let m = app.mock {
                    MockExamView(session: m).id(ObjectIdentifier(m.test))
                } else if let p = app.practice {
                    PracticeView(practice: p).id(p.problem.id)
                } else {
                    ContentUnavailableView {
                        Label {
                            Text("Ready when you are")
                        } icon: {
                            Image("Logo").resizable().scaledToFit().frame(width: 72, height: 72)
                        }
                    } description: {
                        Text(app.emptyFilterMessage ?? "Press Shuffle for a random AIME-level problem.")
                    } actions: {
                        Button("Shuffle") { app.shuffle() }.buttonStyle(.borderedProminent)
                    }
                }
            }
            .toolbar {
                if app.mock == nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button { app.shuffle() } label: { Label("Shuffle", systemImage: "shuffle") }
                    }
                    if app.screen == .problems, app.practice != nil {
                        ToolbarItem(placement: .navigation) {
                            Button { app.screen = .practice } label: { Label("Back to problem", systemImage: "chevron.backward") }
                        }
                    }
                    if app.practice != nil {
                        ToolbarItem(placement: .primaryAction) {
                            Button { withAnimation { aiPanelVisible.toggle() } } label: {
                                Label(aiPanelVisible ? "Hide AI Panel" : "Show AI Panel", systemImage: "sidebar.right")
                            }
                            .help("Show or hide the AI panel (⌥⌘A)")
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showSettings) { SettingsView().environment(app) }
        .sheet(isPresented: $showMockSetup) { MockSetupView().environment(app) }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.database, .data]) { result in
            if case .success(let url) = result {
                do {
                    try ProblemStore.importBank(from: url)
                    app.loadStore()
                    app.refreshDaily()
                } catch {
                    app.storeError = error.localizedDescription
                }
            }
        }
        .onAppear {
            app.modelContext = context
            Task { await app.reachability.probe() }
        }
        .onOpenURL { app.handle(url: $0) }
        .onChange(of: scenePhase) { _, phase in
            // Keeps the widget's precomputed days current and catches a mock whose time ran out.
            if phase == .active { app.refreshDaily(); app.mock?.tick() }
            if phase == .background { try? context.save() }
        }
    }
}

/// Two columns on iPad/Mac; tabs on iPhone.
struct PracticeView: View {
    @Bindable var practice: PracticeModel
    @Environment(\.horizontalSizeClass) private var hSize
    @State private var phoneTab = 0
    @AppStorage("aiPanelVisible") private var aiPanelVisible = true
    @AppStorage("splitFraction") private var splitFraction = 0.5

    var body: some View {
        #if os(iOS)
        if hSize == .compact { phoneLayout } else { twoColumn }
        #else
        twoColumn
        #endif
    }

    private var twoColumn: some View {
        ResizableSplit(fraction: $splitFraction, showRight: aiPanelVisible) {
            ProblemPane(practice: practice)
        } right: {
            AIPane(practice: practice)
        }
    }

    private var phoneLayout: some View {
        TabView(selection: $phoneTab) {
            Tab("Problem", systemImage: "doc.text", value: 0) {
                ProblemPane(practice: practice, showSolutionsInline: false)
            }
            Tab("Solutions", systemImage: "lightbulb", value: 1) {
                SolutionsPage(practice: practice)
            }
            Tab("Chat", systemImage: "bubble.left.and.bubble.right", value: 2) {
                ChatView(practice: practice)
            }
            Tab("Board", systemImage: "pencil.and.outline", value: 3) {
                BoardView(session: practice.tutor, figureURL: practice.figureURL)
            }
        }
        .onChange(of: practice.aiTab) { _, t in phoneTab = t == .board ? 3 : 2 }
    }
}

struct FilterSidebar: View {
    @Environment(AppModel.self) private var app
    @Binding var showSettings: Bool
    @Binding var showImporter: Bool
    @Binding var showMockSetup: Bool
    @Query(sort: \Attempt.date, order: .reverse) private var attempts: [Attempt]

    private let sources: [(String, String)] = [
        ("hf", "AIME & AMC 12"), ("hmmt", "HMMT"), ("pumac", "PUMaC"),
        ("smt", "SMT"), ("bmt", "BMT"), ("cmimc", "CMIMC"), ("mpfg", "Math Prize for Girls"), ("arml", "ARML"),
    ]

    var body: some View {
        @Bindable var settings = app.settings
        List {
            Section("Difficulty") {
                ForEach(Band.allCases, id: \.self) { b in
                    Toggle(b.label, isOn: binding(for: b))
                }
            }
            Section("Topics") {
                ForEach(MathTopic.allCases, id: \.self) { t in
                    Toggle(isOn: topicBinding(t.rawValue)) {
                        Label(t.rawValue, systemImage: t.symbol).foregroundStyle(.primary)
                    }
                }
            }
            Section("Sources") {
                ForEach(sources, id: \.0) { s in
                    Toggle(s.1, isOn: sourceBinding(s.0))
                }
                Toggle("Include AHSME (pre-2000)", isOn: $settings.filter.includeAHSME)
            }
            Section("Options") {
                Toggle("Unseen only", isOn: $settings.unseenOnly)
                Toggle("Integer / multiple-choice answers only", isOn: $settings.filter.aimeFormatOnly)
                Toggle("Favor weak topics and reviews", isOn: $settings.weighted)
                Toggle("Include unverified problems", isOn: $settings.filter.includeNeedsReview)
            }
            Section {
                Button { app.openToday() } label: { Label("Problem of the day", systemImage: "calendar") }
                Button { app.screen = app.screen == .problems ? .practice : .problems } label: {
                    Label("All problems", systemImage: "list.bullet.rectangle")
                }
                .fontWeight(app.screen == .problems ? .semibold : .regular)
            }
            MockSidebarSection(showSetup: $showMockSetup)
            Section("Review") {
                let due = app.reviewQueue()
                Button("Due for review (\(due.count))") {
                    if let id = due.first { app.open(id: id) }
                }.disabled(due.isEmpty)
                NavigationLink("Stats") { StatsView(attempts: attempts) }
            }
            Section("Recent") {
                ForEach(attempts.prefix(8)) { a in
                    Button {
                        app.open(id: a.problemID)
                    } label: {
                        HStack {
                            Image(systemName: a.isCorrect ? "checkmark.circle" : "xmark.circle")
                                .foregroundStyle(a.isCorrect ? .green : .red)
                            Text(a.problemID).font(.caption.monospaced())
                        }
                    }.buttonStyle(.plain)
                }
            }
            Section {
                if let s = app.store { Text("Bank \(s.version)").font(.caption).foregroundStyle(.secondary) }
                Button("Import bank…") { showImporter = true }
                Button("Settings…") { showSettings = true }
            }
        }
        .navigationTitle("AIME Shuffler")
    }

    private func binding(for b: Band) -> Binding<Bool> {
        Binding(get: { app.settings.filter.bands.isEmpty || app.settings.filter.bands.contains(b) },
                set: { on in
                    var bands = app.settings.filter.bands.isEmpty ? Set(Band.allCases) : app.settings.filter.bands
                    if on { bands.insert(b) } else { bands.remove(b) }
                    app.settings.filter.bands = bands.count == Band.allCases.count ? [] : bands
                })
    }

    /// All on = no topic filter. Problems without topic tags only show up with no filter.
    private func topicBinding(_ t: String) -> Binding<Bool> {
        let all = Set(MathTopic.allCases.map(\.rawValue))
        return Binding(get: { app.settings.filter.topics.isEmpty || app.settings.filter.topics.contains(t) },
                       set: { on in
                           var cur = app.settings.filter.topics.isEmpty ? all : app.settings.filter.topics
                           if on { cur.insert(t) } else { cur.remove(t) }
                           app.settings.filter.topics = cur == all ? [] : cur
                       })
    }

    private func sourceBinding(_ s: String) -> Binding<Bool> {
        let all = Set(sources.map(\.0))
        return Binding(get: { app.settings.filter.sources.isEmpty || app.settings.filter.sources.contains(s) },
                       set: { on in
                           var cur = app.settings.filter.sources.isEmpty ? all : app.settings.filter.sources
                           if on { cur.insert(s) } else { cur.remove(s) }
                           app.settings.filter.sources = cur == all ? [] : cur
                       })
    }
}
