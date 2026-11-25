import Foundation
import Security

/// 自动配音的持久化配置，服务密钥由钥匙串单独保存。
struct QuestVoiceConfiguration: Codable, Equatable, Sendable {
    enum Engine: String, Codable, CaseIterable, Identifiable, Sendable {
        case system, gptSovits, voicevox, vits, openAISpeech

        var id: Self { self }
        var title: String {
            switch self {
            case .system: "macOS 系统语音"
            case .gptSovits: "GPT-SoVITS"
            case .voicevox: "VOICEVOX"
            case .vits: "vits-simple-api"
            case .openAISpeech: "OpenAI 兼容语音"
            }
        }
    }

    struct Provider: Codable, Equatable, Sendable {
        var address: String
        var voice: String
        var language = "zh"
        var model = "tts-1"
        var reference = ""
        var prompt = ""
        var promptLanguage = "zh"

        func endpoint() throws -> URL {
            var parts = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines))
            guard let scheme = parts?.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  let host = parts?.host, !host.isEmpty,
                  parts?.user == nil, parts?.password == nil, parts?.query == nil, parts?.fragment == nil else {
                throw QuestVoiceError("请输入有效的 HTTP(S) 服务根地址。")
            }
            if let path = parts?.path, !path.hasSuffix("/") { parts?.path += "/" }
            guard let url = parts?.url else { throw QuestVoiceError("服务地址无法解析。") }
            return url
        }
    }

    var engine: Engine = .system
    var systemVoice = ""
    var rate = 1.0
    var speakerVoicesByEngine: [Engine: String] = [:]
    var speakerVoices: String {
        get { speakerVoicesByEngine[engine] ?? "" }
        set { speakerVoicesByEngine[engine] = newValue }
    }
    var providers: [Engine: Provider] = [:]

    subscript(engine: Engine) -> Provider {
        get {
            if let saved = providers[engine] { return saved }
            switch engine {
            case .system: return Provider(address: "", voice: "")
            case .gptSovits: return Provider(address: "http://127.0.0.1:9880/", voice: "")
            case .voicevox: return Provider(address: "http://127.0.0.1:50021/", voice: "0", language: "ja")
            case .vits: return Provider(address: "http://127.0.0.1:23456/", voice: "VITS:0", language: "auto")
            case .openAISpeech: return Provider(address: "https://api.openai.com/v1/", voice: "alloy")
            }
        }
        set { providers[engine] = newValue }
    }

    /// 角色名匹配整行，可为未配置的 NPC 保留默认声线。
    func voice(for speaker: String) -> String {
        let normalized = Self.normalize(speaker)
        for line in speakerVoices.split(whereSeparator: \.isNewline) where !normalized.isEmpty {
            let pair = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if pair.count == 2, !pair[1].isEmpty, Self.normalize(pair[0]) == normalized { return pair[1] }
        }
        switch engine {
        case .system: return systemVoice
        case .gptSovits: return self[engine].reference
        default: return self[engine].voice
        }
    }

    func validate(voice: String? = nil) throws {
        let provider = self[engine]
        let voice = voice ?? self.voice(for: "")
        if engine != .system { _ = try provider.endpoint() }
        switch engine {
        case .system: break
        case .gptSovits:
            guard !voice.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw QuestVoiceError("请填写 GPT-SoVITS 后端可访问的参考音频路径。")
            }
        case .voicevox:
            guard let id = Int(voice), id >= 0 else { throw QuestVoiceError("VOICEVOX 声线应为数字样式 ID。") }
        case .vits: _ = try Self.vitsVoice(voice)
        case .openAISpeech:
            guard !voice.isEmpty, !provider.model.isEmpty else { throw QuestVoiceError("请填写模型和声线。") }
        }
    }

    static func vitsVoice(_ voice: String) throws -> (String, Int) {
        let parts = voice.split(separator: ":")
        guard parts.count == 2, ["VITS", "BERT-VITS2"].contains(parts[0]),
              let id = Int(parts[1]), id >= 0 else { throw QuestVoiceError("VITS 声线应为 VITS:0 或 BERT-VITS2:0。") }
        return (parts[0].lowercased(), id)
    }

    static func normalize(_ text: String) -> String {
        text.filter { $0.isLetter || $0.isNumber }.lowercased()
    }

    static func credential(for engine: Engine) -> String {
        var query = credentialQuery(for: engine)
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let bytes = item as? Data else { return "" }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func saveCredential(_ key: String, for engine: Engine) throws {
        let query = credentialQuery(for: engine)
        let result: OSStatus
        if key.isEmpty {
            result = SecItemDelete(query as CFDictionary)
            if result == errSecItemNotFound { return }
        } else {
            let data = Data(key.utf8)
            let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            result = update == errSecItemNotFound
                ? SecItemAdd(query.merging([kSecValueData as String: data]) { _, value in value } as CFDictionary, nil)
                : update
        }
        guard result == errSecSuccess else { throw QuestVoiceError("无法更新自动配音服务密钥（\(result)）。") }
    }

    private static func credentialQuery(for engine: Engine) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "io.bettergi.mac.prototype.quest-voice",
         kSecAttrAccount as String: engine.rawValue]
    }
}

struct QuestVoiceError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
