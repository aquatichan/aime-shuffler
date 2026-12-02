import AIMECore
import Foundation
import Security

/// Small Keychain wrapper. Items are synchronizable so the API key follows
/// iCloud Keychain to the user's other devices.
enum Keychain {
    static let service = "local.aimeshuffler"

    static func set(_ value: String?, for account: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanTrue!,
        ]
        SecItemDelete(base as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ account: String) -> String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
}

/// App preferences (non-secret) in UserDefaults.
@Observable final class AppSettings {
    private let d = UserDefaults.standard

    var providerChoice: ProviderChoice {
        didSet { d.set(providerChoice.rawValue, forKey: "providerChoice") }
    }
    var claudeModel: Anthropic.Model {
        didSet { d.set(claudeModel.rawValue, forKey: "claudeModel") }
    }
    var effort: Anthropic.Effort {
        didSet { d.set(effort.rawValue, forKey: "effort") }
    }
    /// e.g. http://192.168.1.20:11434/v1 (LAN), http://lab.tailnet.ts.net:11434/v1 (Tailscale),
    /// or http://127.0.0.1:18080/v1 when an SSH tunnel forwards that port.
    var localBaseURL: String {
        didSet { d.set(localBaseURL, forKey: "localBaseURL") }
    }
    var localModel: String {
        didSet { d.set(localModel, forKey: "localModel") }
    }
    var filter: ProblemFilter {
        didSet { d.set(try? JSONEncoder().encode(filter), forKey: "filter") }
    }
    var unseenOnly: Bool {
        didSet { d.set(unseenOnly, forKey: "unseenOnly") }
    }
    var weighted: Bool {
        didSet { d.set(weighted, forKey: "weighted") }
    }
    var iCloudSync: Bool {
        didSet { d.set(iCloudSync, forKey: "iCloudSync") }
    }
    /// The cloud provider Automatic uses when the local model isn't reachable.
    var fallbackProvider: AIProvider {
        didSet { d.set(fallbackProvider.rawValue, forKey: "fallbackProvider") }
    }
    /// Model ids for the OpenAI-compatible cloud providers, keyed by provider rawValue.
    var cloudModels: [String: String] {
        didSet { d.set(cloudModels, forKey: "cloudModels") }
    }

    func model(for p: AIProvider) -> String {
        switch p {
        case .claude: claudeModel.rawValue
        case .local: localModel
        default: cloudModels[p.rawValue] ?? ""
        }
    }

    func setModel(_ m: String, for p: AIProvider) {
        cloudModels[p.rawValue] = m.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Which providers have a key stored (cached so views don't hit the Keychain on every render).
    private(set) var providersWithKey: Set<AIProvider> = Set(AIProvider.cloud.filter { Keychain.get($0.keyAccount)?.isEmpty == false })

    func apiKey(for p: AIProvider) -> String? {
        p == .local ? localAPIKey : Keychain.get(p.keyAccount)
    }

    func setAPIKey(_ key: String?, for p: AIProvider) {
        let k = key?.trimmingCharacters(in: .whitespacesAndNewlines)
        if p == .local { localAPIKey = k; return }
        Keychain.set(k, for: p.keyAccount)
        if k?.isEmpty == false { providersWithKey.insert(p) } else { providersWithKey.remove(p) }
    }

    /// Cloud providers ready to use: a key, plus a model for the OpenAI-compatible ones.
    var configuredProviders: Set<AIProvider> {
        providersWithKey.filter { $0 == .claude || !model(for: $0).isEmpty }
    }

    /// OpenAI-style endpoint for every provider except Claude.
    func endpoint(for p: AIProvider) -> OpenAICompatible.Endpoint? {
        switch p {
        case .claude: return nil
        case .local: return localEndpoint
        default: return OpenAICompatible.Endpoint.cloud(p, apiKey: apiKey(for: p), model: model(for: p))
        }
    }

    var hasAnthropicKey: Bool { providersWithKey.contains(.claude) }

    var anthropicKey: String? {
        get { apiKey(for: .claude) }
        set { setAPIKey(newValue, for: .claude) }
    }
    var localAPIKey: String? {
        get { Keychain.get("local_api_key") }
        set { Keychain.set(newValue, for: "local_api_key") }
    }

    init() {
        providerChoice = ProviderChoice(rawValue: d.string(forKey: "providerChoice") ?? "") ?? .automatic
        claudeModel = Anthropic.Model(rawValue: d.string(forKey: "claudeModel") ?? "") ?? .opus
        effort = Anthropic.Effort(rawValue: d.string(forKey: "effort") ?? "") ?? .medium
        localBaseURL = d.string(forKey: "localBaseURL") ?? "http://192.168.1.20:11434/v1"
        localModel = d.string(forKey: "localModel") ?? "qwen3:32b"
        filter = (d.data(forKey: "filter")).flatMap { try? JSONDecoder().decode(ProblemFilter.self, from: $0) } ?? ProblemFilter()
        unseenOnly = d.bool(forKey: "unseenOnly")
        weighted = d.object(forKey: "weighted") as? Bool ?? true
        iCloudSync = d.bool(forKey: "iCloudSync")
        fallbackProvider = AIProvider(rawValue: d.string(forKey: "fallbackProvider") ?? "") ?? .claude
        cloudModels = d.dictionary(forKey: "cloudModels") as? [String: String] ?? [:]
    }

    var localEndpoint: OpenAICompatible.Endpoint? {
        guard let u = URL(string: localBaseURL), u.scheme != nil else { return nil }
        return OpenAICompatible.Endpoint(baseURL: u, model: localModel, apiKey: localAPIKey)
    }
}
