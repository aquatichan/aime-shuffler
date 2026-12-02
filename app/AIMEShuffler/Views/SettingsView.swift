import AIMECore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var apiKey = ""
    @State private var localKey = ""

    var body: some View {
        @Bindable var s = app.settings
        NavigationStack {
            Form {
                Section("Which AI") {
                    Picker("Provider", selection: $s.providerChoice) {
                        Text("Automatic: local when reachable, else Claude").tag(ProviderChoice.automatic)
                        Text("Always local").tag(ProviderChoice.local)
                        Text("Always Claude").tag(ProviderChoice.claude)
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
                    SecureField("API key (optional)", text: $localKey)
                } header: {
                    Text("Local model (OpenAI-compatible)")
                } footer: {
                    Text("Ollama: http://<lab-ip>:11434/v1 · LM Studio: http://<lab-ip>:1234/v1. Away from home, use Tailscale (http://<lab>.<tailnet>.ts.net:11434/v1) or an SSH tunnel to 127.0.0.1.")
                }
                Section {
                    SecureField("Anthropic API key", text: $apiKey)
                    Picker("Model", selection: $s.claudeModel) {
                        ForEach(Anthropic.Model.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    Picker("Thinking", selection: $s.effort) {
                        ForEach(Anthropic.Effort.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                } header: {
                    Text("Claude")
                } footer: {
                    Text("The key is stored in your Keychain and synced with iCloud Keychain. Requests go straight from this device to api.anthropic.com.")
                }
                Section("Sync") {
                    Toggle("Sync progress with iCloud (restart to apply)", isOn: $s.iCloudSync)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        app.settings.anthropicKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                        app.settings.localAPIKey = localKey
                        Task { await app.reachability.probe() }
                        dismiss()
                    }
                }
            }
            .onAppear {
                apiKey = app.settings.anthropicKey ?? ""
                localKey = app.settings.localAPIKey ?? ""
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 560)
        #endif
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
            Section("By source") {
                ForEach(Array(Set(finals.map(\.source))).sorted(), id: \.self) { s in
                    row(s.uppercased(), finals.filter { $0.source == s })
                }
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
