import AppKit
import AVFoundation
import Observation
import os

/// 复用实时触发的画面运行自动配音。每次只合成和播放当前对白，离开对话即取消。
@MainActor
@Observable
final class QuestVoice {
    enum Stage: Int, CaseIterable {
        case scene, ocr, speaker, routing, synthesis, playback

        var title: String {
            switch self {
            case .scene: "对话界面"
            case .ocr: "OCR"
            case .speaker: "角色"
            case .routing: "声线"
            case .synthesis: "合成"
            case .playback: "播放"
            }
        }
    }

    private static let settingsKey = "QuestVoiceConfiguration"
    private static let enabledKey = "QuestVoiceEnabled"
    private(set) var configuration = UserDefaults.standard.data(forKey: settingsKey)
        .flatMap { try? JSONDecoder().decode(QuestVoiceConfiguration.self, from: $0) } ?? QuestVoiceConfiguration()
    private(set) var enabled = UserDefaults.standard.bool(forKey: enabledKey)
    private(set) var stage: Stage?
    private(set) var status = UserDefaults.standard.bool(forKey: enabledKey) ? "等待截图器" : "已关闭"
    private(set) var speaker = ""
    private(set) var voice = ""
    private(set) var dialogue = ""
    private(set) var recent: [String] = []
    private(set) var validating = false
    private(set) var validation = ""
    private(set) var editing = false

    @ObservationIgnored private let reader = QuestVoiceReader()
    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var sampling: Task<Void, Never>?
    @ObservationIgnored private var playback: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var nextSample = ContinuousClock.now
    @ObservationIgnored private var holdUntil = ContinuousClock.now
    @ObservationIgnored private var entered: ContinuousClock.Instant?
    @ObservationIgnored private var lastSeen: ContinuousClock.Instant?
    @ObservationIgnored private var spoken: QuestVoiceReader.Line?
    @ObservationIgnored private var candidate: QuestVoiceReader.Line?
    @ObservationIgnored private var candidateSince = ContinuousClock.now
    @ObservationIgnored private var cachedCredential: String?
    @ObservationIgnored private let logger = Logger(subsystem: "io.bettergi.mac.prototype", category: "QuestVoice")

    static let directory = BetterFIPaths.applicationSupport.appendingPathComponent("QuestVoice", isDirectory: true)
    static let logFile = directory.appendingPathComponent("quest-voice.log")

    func setEnabled(_ value: Bool) {
        enabled = value
        UserDefaults.standard.set(value, forKey: Self.enabledKey)
        pause(value ? "等待截图器" : "已关闭")
    }

    func setEditing(_ value: Bool) {
        editing = value
        pause(value ? "设置编辑中" : enabled ? "等待对话界面" : "已关闭")
    }

    func save(_ value: QuestVoiceConfiguration) throws {
        try value.validate()
        let data = try JSONEncoder().encode(value)
        configuration = value
        cachedCredential = nil
        UserDefaults.standard.set(data, forKey: Self.settingsKey)
        validation = ""
        event("已保存 \(value.engine.title) 配置")
    }

    func validate(_ value: QuestVoiceConfiguration? = nil) {
        do {
            try (value ?? configuration).validate()
            validation = "配置有效，可用试听检查合成和播放。"
        } catch { validation = error.localizedDescription }
    }

    func preview(_ value: QuestVoiceConfiguration, key: String) async {
        guard !validating else { return }
        validating = true
        defer { validating = false }
        do {
            try await play(text: "你好，这是一段自动配音试听。", speaker: "", config: value, key: key)
            validation = "合成和播放成功。"
            event("\(value.engine.title) 试听完成")
        } catch is CancellationError {
            validation = ""
        } catch {
            validation = error.localizedDescription
        }
    }

    func stopPreview() { stopSound() }

    /// 捕获失焦、独立任务和截图器停用都清理在途任务，防止旧台词在新画面播放。
    func pause(_ reason: String) {
        if entered != nil || sampling != nil || playback != nil || stage != nil {
            resetDialogue()
            stage = nil
        }
        if status != reason { status = reason }
    }

    /// 返回当前是否需要给配音留出时间，防止自动剧情抢先推进。
    func observe(_ image: CGImage, talk: Bool) -> Bool {
        guard enabled, !editing else { return false }
        let now = ContinuousClock.now
        if !talk {
            if let lastSeen, now - lastSeen < .milliseconds(500) { return playback != nil }
            pause("等待对话界面")
            return false
        }
        lastSeen = now
        if entered == nil {
            entered = now
            holdUntil = now + .milliseconds(900)
            stage = .scene
            status = "已识别对话界面"
        }
        if now >= nextSample, sampling == nil {
            nextSample = now + .milliseconds(180)
            let current = generation
            sampling = Task { [weak self] in
                guard let self else { return }
                do {
                    let line = try await reader.read(image)
                    guard !Task.isCancelled, current == generation else { return }
                    accept(line)
                } catch is CancellationError {
                } catch {
                    if generation == current { event(error.localizedDescription) }
                }
                if generation == current { sampling = nil }
            }
        }
        return playback != nil || now < holdUntil
    }

    /// 自动剧情推进后给下一句字幕一次完整的识别窗口。
    func didAdvance() {
        entered = nil
        candidate = nil
        holdUntil = .now + .milliseconds(700)
    }

    func openLog(folder: Bool) {
        do {
            try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: Self.logFile.path) { try Data().write(to: Self.logFile) }
            NSWorkspace.shared.open(folder ? Self.directory : Self.logFile)
        } catch { validation = error.localizedDescription }
    }

    private func accept(_ line: QuestVoiceReader.Line?) {
        guard let line else {
            if spoken == nil { stage = .ocr; status = "等待清晰的角色名和台词" }
            candidate = nil
            return
        }
        let now = ContinuousClock.now
        let identity = line.identity
        if let spoken, spoken.speaker == line.speaker,
           spoken.identity.hasPrefix(identity) || identity.hasPrefix(spoken.identity) { return }
        if candidate?.identity != identity || candidate?.speaker != line.speaker {
            candidate = line
            candidateSince = now
            if let entered { holdUntil = min(entered + .seconds(2), now + .milliseconds(400)) }
            return
        }
        guard now - candidateSince >= .milliseconds(180) else { return }
        spoken = line
        speaker = line.speaker
        dialogue = line.text
        let config = configuration
        let id = config.voice(for: line.speaker)
        if config.engine == .system {
            voice = AVSpeechSynthesisVoice(identifier: id)?.name ?? "系统默认中文语音"
        } else if config.engine == .gptSovits {
            voice = (id as NSString).lastPathComponent
        } else {
            voice = id.isEmpty ? config.engine.title : id
        }
        stage = .routing
        status = "正在准备配音"
        let previous = playback
        previous?.cancel()
        stopSound()
        let current = generation
        playback = Task { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled, current == generation else { return }
            do {
                let key = credential(for: config.engine)
                try await play(text: line.text, speaker: line.speaker, config: config, key: key, automatic: true)
                event("已播放 \(line.speaker) 的台词")
                status = "等待下一句台词"
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, current == generation else { return }
                status = "配音失败"
                event(error.localizedDescription)
            }
            if current == generation { playback = nil }
        }
    }

    private func credential(for engine: QuestVoiceConfiguration.Engine) -> String {
        guard engine == .openAISpeech || engine == .vits else { return "" }
        if let cachedCredential { return cachedCredential }
        let key = QuestVoiceConfiguration.credential(for: engine)
        cachedCredential = key
        return key
    }

    private func play(text: String, speaker: String, config: QuestVoiceConfiguration, key: String,
                      automatic: Bool = false) async throws {
        try Task.checkCancellation()
        if automatic { stage = .synthesis; status = "正在合成语音" }
        if config.engine == .system {
            let utterance = AVSpeechUtterance(string: text)
            guard let chosenVoice = AVSpeechSynthesisVoice(identifier: config.voice(for: speaker))
                ?? AVSpeechSynthesisVoice(language: "zh-CN") else {
                throw QuestVoiceError("macOS 中没有可用的中文朗读声线。")
            }
            utterance.voice = chosenVoice
            utterance.rate = min(AVSpeechUtteranceMaximumSpeechRate,
                                 max(AVSpeechUtteranceMinimumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * Float(config.rate)))
            if automatic { stage = .playback; status = "正在播放" }
            synthesizer.speak(utterance)
            try await Task.sleep(for: .milliseconds(120))
            while synthesizer.isSpeaking { try await Task.sleep(for: .milliseconds(50)) }
        } else {
            let data = try await QuestVoiceSynthesis.audio(text: text, speaker: speaker, config: config, key: key)
            try Task.checkCancellation()
            let audio = try AVAudioPlayer(data: data)
            guard audio.play() else { throw QuestVoiceError("无法播放语音服务返回的音频。") }
            player = audio
            if automatic { stage = .playback; status = "正在播放" }
            while audio.isPlaying { try await Task.sleep(for: .milliseconds(50)) }
            if player === audio { player = nil }
        }
    }

    private func stopSound() {
        synthesizer.stopSpeaking(at: .immediate)
        player?.stop()
        player = nil
    }

    private func resetDialogue() {
        generation += 1
        sampling?.cancel()
        sampling = nil
        playback?.cancel()
        playback = nil
        stopSound()
        entered = nil
        lastSeen = nil
        spoken = nil
        candidate = nil
        holdUntil = .now
        nextSample = .now
        speaker = ""
        voice = ""
        dialogue = ""
    }

    private func event(_ message: String) {
        let line = "\(Date().formatted(date: .omitted, time: .standard))  \(message)"
        recent.insert(line, at: 0)
        if recent.count > 8 { recent.removeLast() }
        logger.info("\(message, privacy: .private)")
        // 仅保存运行事件，台词和密钥不写入日志。
        do {
            try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: Self.logFile.path) { try Data().write(to: Self.logFile) }
            let file = try FileHandle(forWritingTo: Self.logFile)
            defer { try? file.close() }
            if try file.seekToEnd() > 512 * 1024 { try file.truncate(atOffset: 0); try file.seek(toOffset: 0) }
            try file.write(contentsOf: Data((line + "\n").utf8))
        } catch { logger.error("无法保存自动配音日志。") }
    }
}
