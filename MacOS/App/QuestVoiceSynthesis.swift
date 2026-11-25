import Foundation

/// 使用 Windows 版同名后端的合成协议，请求只发往用户选定的实例。
enum QuestVoiceSynthesis {
    static func audio(text: String, speaker: String, config: QuestVoiceConfiguration, key: String) async throws -> Data {
        let voice = config.voice(for: speaker)
        try config.validate(voice: voice)
        let provider = config[config.engine]
        let base = try provider.endpoint()
        let rate = min(2, max(0.5, config.rate))
        switch config.engine {
        case .system: throw QuestVoiceError("系统语音由 macOS 本地播放。")
        case .gptSovits:
            return try await send(base, "tts", body: [
                "text": text, "text_lang": provider.language, "ref_audio_path": voice,
                "prompt_text": voice == provider.reference ? provider.prompt : "", "prompt_lang": provider.promptLanguage,
                "media_type": "wav", "text_split_method": "cut5", "streaming_mode": false, "speed_factor": rate
            ])
        case .voicevox:
            let query = try await send(base, "audio_query", query: ["speaker": voice, "text": text])
            guard var body = try JSONSerialization.jsonObject(with: query) as? [String: Any] else {
                throw QuestVoiceError("VOICEVOX 返回的语音查询无效。")
            }
            body["speedScale"] = rate
            return try await send(base, "synthesis", query: ["speaker": voice], body: body)
        case .vits:
            let (model, id) = try QuestVoiceConfiguration.vitsVoice(voice)
            return try await send(base, "voice/\(model)", body: [
                "text": text, "id": id, "lang": provider.language, "length": 1 / rate,
                "format": "wav", "streaming": false
            ], headers: key.isEmpty ? [:] : ["X-API-KEY": key])
        case .openAISpeech:
            return try await send(base, "audio/speech", body: [
                "model": provider.model, "voice": voice, "input": text, "response_format": "mp3", "speed": rate
            ], headers: key.isEmpty ? [:] : ["Authorization": "Bearer \(key)"])
        }
    }

    private static func send(_ base: URL, _ path: String, query: [String: String] = [:],
                             body: [String: Any]? = nil, headers: [String: String] = [:]) async throws -> Data {
        var endpoint = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        if !query.isEmpty { endpoint?.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        guard let url = endpoint?.url else { throw QuestVoiceError("语音服务请求地址无效。") }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw QuestVoiceError("语音服务返回 HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)。")
        }
        guard !data.isEmpty, data.count <= 24 * 1024 * 1024 else { throw QuestVoiceError("服务返回的音频大小无效。") }
        return data
    }

    private static let session = URLSession(configuration: .ephemeral, delegate: RejectRedirect(), delegateQueue: nil)

    /// 避免重定向将对白、参考路径或密钥转发给另一个地址。
    private final class RejectRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
