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

    /// Cached so views can check it cheaply; the key itself stays in the Keychain.
    private(set) var hasAnthropicKey = Keychain.get("anthropic_api_key")?.isEmpty == false

    var anthropicKey: String? {
        get { Keychain.get("anthropic_api_key") }
        set {
            Keychain.set(newValue, for: "anthropic_api_key")
            hasAnthropicKey = newValue?.isEmpty == false
        }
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
    }

    var localEndpoint: OpenAICompatible.Endpoint? {
        guard let u = URL(string: localBaseURL), u.scheme != nil else { return nil }
        return OpenAICompatible.Endpoint(baseURL: u, model: localModel, apiKey: localAPIKey)
    }
}
