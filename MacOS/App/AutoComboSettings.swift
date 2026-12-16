import Foundation
import Observation
import Security

/// 复用 Windows 自动连招卡片的配置语义，API 密钥由本机钥匙串保存。
@MainActor
@Observable
final class AutoComboSettings {
    enum Field: String {
        case provider = "Provider"
        case endpoint = "PlanningLlmEndpoint"
        case model = "ModelName"
        case apiKey = "ApiKey"
        case mainPrompt = "MainPrompt"
        case fallbackPrompt = "FallbackPrompt"
        case extraPrompt = "ExtraPrompt"

        init?(binding: String?) {
            let prefix = "Config.AutoComboBuildConfig."
            guard let binding, binding.hasPrefix(prefix) else { return nil }
            self.init(rawValue: String(binding.dropFirst(prefix.count)))
        }
    }

    private static let key = "AutoCombo.Settings"
    private var values = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
    private var secret = AutoComboSettings.loadSecret()
    private(set) var secretIssue: String?
    var models: [String] = []
    var descriptions = UserDefaults.standard.dictionary(forKey: "AutoCombo.AvatarDescriptions") as? [String: String] ?? [:] {
        didSet { UserDefaults.standard.set(descriptions, forKey: "AutoCombo.AvatarDescriptions") }
    }

    subscript(_ field: Field) -> String {
        get {
            if field == .apiKey { return secret }
            return values[field.rawValue] ?? (field == .provider ? AutoComboPlanner.Provider.openAI.rawValue : "")
        }
        set {
            if field == .apiKey {
                secret = newValue
                let status = Self.saveSecret(newValue)
                secretIssue = status == errSecSuccess ? nil : "连招密钥写入钥匙串失败（\(status)）。"
            } else {
                values[field.rawValue] = newValue
                UserDefaults.standard.set(values, forKey: Self.key)
                if field == .provider || field == .endpoint { models = [] }
            }
        }
    }

    var snapshot: AutoComboPlanner.Settings {
        .init(provider: AutoComboPlanner.Provider(rawValue: self[.provider]) ?? .openAI,
              endpoint: self[.endpoint], model: self[.model], apiKey: self[.apiKey],
              mainPrompt: self[.mainPrompt], fallbackPrompt: self[.fallbackPrompt],
              extraPrompt: self[.extraPrompt], avatarDescriptions: descriptions)
    }

    private static var secretQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "io.bettergi.mac.prototype.autocombo",
         kSecAttrAccount as String: "model-token"]
    }

    private static func loadSecret() -> String {
        var query = secretQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    private static func saveSecret(_ text: String) -> OSStatus {
        let query = secretQuery
        if text.isEmpty {
            let result = SecItemDelete(query as CFDictionary)
            return result == errSecItemNotFound ? errSecSuccess : result
        }
        let credentials = [kSecValueData as String: Data(text.utf8)]
        let result = SecItemUpdate(query as CFDictionary, credentials as CFDictionary)
        guard result == errSecItemNotFound else { return result }
        return SecItemAdd(query.merging(credentials) { _, new in new } as CFDictionary, nil)
    }
}
