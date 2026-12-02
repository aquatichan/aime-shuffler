import SwiftData
import SwiftUI

@main
struct AIMEShufflerApp: App {
    @State private var app = AppModel()
    @AppStorage("aiPanelVisible") private var aiPanelVisible = true
    let container: ModelContainer

    init() {
        let schema = Schema([Attempt.self, ReviewRecord.self, ProblemNote.self, TutorThread.self, MockTest.self])
        let sync = UserDefaults.standard.bool(forKey: "iCloudSync")
        let config = ModelConfiguration(schema: schema, cloudKitDatabase: sync ? .automatic : .none)
        do {
            container = try ModelContainer(for: schema, configurations: config)
        } catch {
            // CloudKit misconfiguration (no container / not signed in): fall back to local only.
            container = try! ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, cloudKitDatabase: .none))
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
        }
        .modelContainer(container)
        #if os(macOS)
        .defaultSize(width: 1280, height: 820)
        #endif
        .commands {
            SidebarCommands()  // View → Toggle Sidebar (⌃⌘S)
            CommandGroup(after: .sidebar) {
                Button(aiPanelVisible ? "Hide AI Panel" : "Show AI Panel") { aiPanelVisible.toggle() }
                    .keyboardShortcut("a", modifiers: [.command, .option])
            }
            CommandMenu("Practice") {
                Button("Shuffle") { app.shuffle() }.keyboardShortcut("r", modifiers: .command)
                Button("Reveal Solutions") { app.practice?.revealSolutions() }.keyboardShortcut("e", modifiers: .command)
                Button("Toggle Board") {
                    if let p = app.practice { p.aiTab = p.aiTab == .board ? .chat : .board }
                }.keyboardShortcut("b", modifiers: .command)
            }
        }
    }
}
