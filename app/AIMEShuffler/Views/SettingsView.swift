import AIMECore
import SwiftUI
import SwiftData

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    // Edited here, saved on Done. Keys go to the Keychain.
    @State private var keys: [AIProvider: String] = [:]
    @State private var models: [AIProvider: String] = [:]
    @State private var modelLists: [AIProvider: [String]] = [:]
    @State private var loading: AIProvider?
    @State private var loadErrors: [AIProvider: String] = [:]

    private let openAIStyle: [AIProvider] = [.openai, .gemini, .openrouter]

    var body: some View {
        @Bindable var s = app.settings
        NavigationStack {
            Form {
                Section("Which AI") {
                    Picker("Use", selection: $s.providerChoice) {
                        Text("Automatic").tag(ProviderChoice.automatic)
                        ForEach(AIProvider.allCases) { p in
                            Text(p.displayName).tag(ProviderChoice(rawValue: p.rawValue)!)
                        }
                    }
                    if s.providerChoice == .automatic {
                        Picker("When the local model isn't reachable, use", selection: $s.fallbackProvider) {
                            ForEach(AIProvider.cloud) { Text($0.displayName).tag($0) }
                        }
                    }
                    LabeledContent("Local server") {
                        HStack {
                            Circle().fill(app.reachability.reachable ? .green : .orange).frame(width: 8, height: 8)
                            Text(app.reachability.reachable ? "reachable" : "not reachable")
                            Button("Test") { Task { await app.reachability.probe() } }
                        }
                    }
                }
                Section {
                    TextField("Base URL", text: $s.localBaseURL)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                    TextField("Model name", text: $s.localModel).autocorrectionDisabled()
                    SecureField("API key (optional)", text: key(.local))
                } header: {
                    Text("Local model (OpenAI-compatible)")
                } footer: {
                    Text("Ollama: http://<lab-ip>:11434/v1 · LM Studio: http://<lab-ip>:1234/v1. Away from home, use Tailscale (http://<lab>.<tailnet>.ts.net:11434/v1) or an SSH tunnel to 127.0.0.1.")
                }
                Section {
                    SecureField("Anthropic API key", text: key(.claude))
                    Picker("Model", selection: $s.claudeModel) {
                        ForEach(Anthropic.Model.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    Picker("Thinking", selection: $s.effort) {
                        ForEach(Anthropic.Effort.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                } header: {
                    Text("Claude")
                } footer: {
                    keyFooter(.claude)
                }
                ForEach(openAIStyle) { p in
                    Section {
                        SecureField("\(p.displayName) API key", text: key(p))
                        HStack {
                            TextField("Model", text: model(p), prompt: Text(p.modelPlaceholder))
                                .autocorrectionDisabled()
                            modelMenu(p)
                        }
                        if let err = loadErrors[p] {
                            Text(err).font(.caption).foregroundStyle(.red)
                        }
                    } header: {
                        Text(p.displayName)
                    } footer: {
                        keyFooter(p)
                    }
                }
                Section("Sync") {
                    Toggle("Sync progress with iCloud (restart to apply)", isOn: $s.iCloudSync)
                }
                Section("Experiments") {
                    NavigationLink("AoPS offline test") { AoPSTestView() }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { save(); dismiss() }
                }
            }
            .onAppear(perform: load)
        }
        #if os(macOS)
        .frame(minWidth: 540, minHeight: 620)
        #endif
    }

    // MARK: pieces

    private func key(_ p: AIProvider) -> Binding<String> {
        Binding(get: { keys[p] ?? "" }, set: { keys[p] = $0 })
    }

    private func model(_ p: AIProvider) -> Binding<String> {
        Binding(get: { models[p] ?? "" }, set: { models[p] = $0 })
    }

    @ViewBuilder private func keyFooter(_ p: AIProvider) -> some View {
        HStack(spacing: 4) {
            Text("Stored in your Keychain. Requests go straight from this device to \(p.displayName).")
            if let url = p.keyPage { Link("Get a key", destination: url) }
        }
    }

    private func modelMenu(_ p: AIProvider) -> some View {
        Menu {
            if let list = modelLists[p], !list.isEmpty {
                ForEach(list, id: \.self) { m in Button(m) { models[p] = m } }
            } else {
                Text("Press to load the list")
            }
        } label: {
            if loading == p { ProgressView().controlSize(.small) } else { Text("Models") }
        } primaryAction: {
            Task { await loadModels(p) }
        }
        .fixedSize()
        .disabled((keys[p] ?? "").isEmpty)
        .help("Load the models your key can use")
    }

    // MARK: actions

    private func load() {
        for p in AIProvider.allCases { keys[p] = app.settings.apiKey(for: p) ?? "" }
        for p in openAIStyle { models[p] = app.settings.model(for: p) }
    }

    private func save() {
        for p in AIProvider.allCases { app.settings.setAPIKey(keys[p], for: p) }
        for p in openAIStyle { app.settings.setModel(models[p] ?? "", for: p) }
        Task { await app.reachability.probe() }
    }

    private func loadModels(_ p: AIProvider) async {
        guard let base = p.defaultBaseURL, let k = keys[p], !k.isEmpty else { return }
        loading = p
        loadErrors[p] = nil
        defer { loading = nil }
        let ep = OpenAICompatible.Endpoint(baseURL: base, model: "", apiKey: k, extraHeaders: p.extraHeaders)
        do {
            let (data, resp) = try await URLSession.shared.data(for: OpenAICompatible.modelsRequest(endpoint: ep))
            if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                loadErrors[p] = "\(p.displayName) answered \(http.statusCode). Check the key."
                return
            }
            let ids = OpenAICompatible.parseModelIDs(data)
            modelLists[p] = ids
            if ids.isEmpty { loadErrors[p] = "No models returned." }
        } catch {
            loadErrors[p] = error.localizedDescription
        }
    }
}

/// Stats as a screen of its own in the detail column.
struct StatsScreen: View {
    @Query(sort: \Attempt.date) private var attempts: [Attempt]

    var body: some View {
        NavigationStack { StatsView(attempts: attempts) }
    }
}

struct StatsView: View {
    let attempts: [Attempt]

    var body: some View {
        let finals = Dictionary(grouping: attempts, by: \.problemID).compactMap { $0.value.max(by: { $0.date < $1.date }) }
        let solved = finals.filter(\.isCorrect).count
        List {
            Section("Overall") {
                LabeledContent("Problems attempted", value: "\(finals.count)")
                LabeledContent("Solved", value: "\(solved)")
                if !finals.isEmpty {
                    LabeledContent("Accuracy", value: "\(Int(Double(solved) / Double(finals.count) * 100))%")
                }
            }
            Section("By difficulty") {
                ForEach(Band.allCases, id: \.self) { b in
                    let xs = finals.filter { $0.band == b.rawValue }
                    row(b.label, xs)
                }
            }
            Section("By topic") {
                let tagged = finals.filter { !$0.topics.isEmpty }
                if tagged.isEmpty {
                    Text("No topic-tagged problems attempted yet.").foregroundStyle(.secondary)
                } else {
                    ForEach(MathTopic.allCases, id: \.self) { t in
                        let xs = tagged.filter { $0.topics.contains(t.rawValue) }
                        if !xs.isEmpty { row(t.rawValue, xs) }
                    }
                }
            }
            Section("By source") {
                ForEach(Array(Set(finals.map(\.source))).sorted(), id: \.self) { s in
                    row(s.uppercased(), finals.filter { $0.source == s })
                }
            }
        }
        .overlay {
            if attempts.isEmpty {
                ContentUnavailableView("No attempts yet", systemImage: "chart.xyaxis.line",
                                       description: Text("Solve a few problems and your stats show up here."))
            }
        }
        .navigationTitle("Stats")
    }

    @ViewBuilder private func row(_ title: String, _ xs: [Attempt]) -> some View {
        let ok = xs.filter(\.isCorrect)
        let times = ok.map(\.seconds).sorted()
        let median = times.isEmpty ? nil : times[times.count / 2]
        LabeledContent(title) {
            Text("\(ok.count)/\(xs.count)" + (median.map { " · median \(Int($0 / 60))m" } ?? ""))
        }
    }
}
