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
    /// On iPhone the split view is one stack; start on the problem, with the menu one tap back.
    @State private var compactColumn: NavigationSplitViewColumn = .detail

    var body: some View {
        NavigationSplitView(columnVisibility: $sidebar, preferredCompactColumn: $compactColumn) {
            FilterSidebar(showSettings: $showSettings, showImporter: $showImporter, showMockSetup: $showMockSetup,
                          onNavigate: { compactColumn = .detail })
                .navigationSplitViewColumnWidth(min: 180, ideal: 240, max: 400)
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
                } else if app.screen == .stats {
                    StatsScreen()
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
                    if app.screen != .practice, app.practice != nil {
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
        .onOpenURL { app.handle(url: $0); compactColumn = .detail }
        .onChange(of: app.mock != nil) { _, inMock in if inMock { compactColumn = .detail } }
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

/// Navigation first; every filter lives in one sheet, summarized in a single row here.
struct FilterSidebar: View {
    @Environment(AppModel.self) private var app
    @Binding var showSettings: Bool
    @Binding var showImporter: Bool
    @Binding var showMockSetup: Bool
    var onNavigate: () -> Void = {}
    @State private var showFilters = false
    @Query(sort: \Attempt.date, order: .reverse) private var attempts: [Attempt]

    var body: some View {
        List {
            Section {
                Button { app.shuffle(); onNavigate() } label: { Label("Shuffle", systemImage: "shuffle") }
                Button { showFilters = true } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Label("Filters", systemImage: "line.3.horizontal.decrease.circle")
                        Text(FilterSheet.summary(app.settings.filter))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            .padding(.leading, 28)
                    }
                }
            }
            Section {
                Button { app.openToday(); onNavigate() } label: { Label("Problem of the day", systemImage: "calendar") }
                Button { app.show(.problems); onNavigate() } label: {
                    Label("All problems", systemImage: "list.bullet.rectangle")
                }
                .fontWeight(app.screen == .problems && app.mock == nil ? .semibold : .regular)
                let due = app.reviewQueue()
                Button {
                    if let id = due.first { app.open(id: id); onNavigate() }
                } label: {
                    HStack {
                        Label("Review", systemImage: "arrow.counterclockwise")
                        Spacer()
                        if !due.isEmpty {
                            Text("\(due.count)").font(.caption.monospacedDigit().weight(.semibold))
                                .padding(.horizontal, 7).padding(.vertical, 1)
                                .background(Color.accentColor.opacity(0.15), in: Capsule())
                        }
                    }
                }
                .disabled(due.isEmpty)
                Button { app.show(.stats); onNavigate() } label: { Label("Stats", systemImage: "chart.xyaxis.line") }
                    .fontWeight(app.screen == .stats && app.mock == nil ? .semibold : .regular)
            }
            MockSidebarSection(showSetup: $showMockSetup)
            if !attempts.isEmpty {
                Section("Recent") {
                    ForEach(attempts.prefix(5)) { a in
                        Button {
                            app.open(id: a.problemID)
                            onNavigate()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: a.isCorrect ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .foregroundStyle(a.isCorrect ? .green : .red)
                                Text(a.problemID).font(.caption.monospaced()).lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            Section {
                Button { showSettings = true } label: { Label("Settings", systemImage: "gearshape") }
                Button { showImporter = true } label: { Label("Import bank…", systemImage: "square.and.arrow.down") }
                if let s = app.store { Text("Bank \(s.version)").font(.caption2).foregroundStyle(.tertiary) }
            }
        }
        .navigationTitle("AIME Shuffler")
        .sheet(isPresented: $showFilters) { FilterSheet().environment(app) }
    }
}
