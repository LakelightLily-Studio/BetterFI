import CoreMedia
import Foundation
import Observation
@preconcurrency import ScreenCaptureKit

/// 管理游戏音频流、Silero 推理和设置页诊断。音频独立于画面与前台输入。
@MainActor
@Observable
final class AutoStoryAudio {
    struct Reading: Decodable, Sendable {
        let probability: Double
        let rms: Double
        let peak: Double
    }

    enum WaitResult {
        case waiting(String)
        case done
        case unavailable
    }

    private(set) var reading: Reading?
    private(set) var verdict = "等待游戏音频"
    private(set) var status = "等待原神窗口"
    private(set) var decision = "当前没有等待选项"
    private(set) var recordingStatus = "未录音"
    private(set) var isRecording = false
    @ObservationIgnored private var recording: AutoStoryWaveRecording?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var windowID: CGWindowID?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var retryAt = ContinuousClock.now
    @ObservationIgnored private var lastSample: ContinuousClock.Instant?
    @ObservationIgnored private var voiceSince: ContinuousClock.Instant?
    @ObservationIgnored private var lastSpeech: ContinuousClock.Instant?
    @ObservationIgnored private var quietSince: ContinuousClock.Instant?
    @ObservationIgnored private var publishAt = ContinuousClock.now
    @ObservationIgnored private var diagnostic = false

    /// 诊断开启时即使没有识别画面也持续取音；普通等待仅由运行中的触发器请求。
    func reconcile(source: PlayCoverGame.WindowSource?, diagnostics: Bool) {
        diagnostic = diagnostics
        if !diagnostics { finishRecording() }
        guard let source else {
            stop()
            if status != "等待原神窗口" { status = "等待原神窗口" }
            return
        }
        if windowID != source.windowID {
            stop()
            windowID = source.windowID
        }
        if task != nil, diagnostics, lastSample.map({ ContinuousClock.now - $0 < .seconds(1) }) != true,
           status != "等待游戏音频采样" {
            status = "等待游戏音频采样"
            reading = nil
            verdict = "等待游戏音频"
        }
        guard task == nil, ContinuousClock.now >= retryAt else { return }
        generation += 1
        let activeGeneration = generation
        status = "正在连接游戏音频"
        task = Task {
            await run(source: source, generation: activeGeneration)
            if activeGeneration == generation {
                task = nil
                retryAt = .now + .seconds(2)
            }
        }
    }

    /// 取消采样、清空等待判据并完成已开启的录音。
    func stop() {
        if task != nil || windowID != nil {
            generation += 1
            task?.cancel()
            task = nil
            windowID = nil
            retryAt = .now
            lastSample = nil
            lastSpeech = nil
            voiceSince = nil
            quietSince = nil
            reading = nil
            verdict = "等待游戏音频"
        }
        finishRecording()
    }

    func report(_ text: String) {
        if diagnostic, decision != text { decision = text }
    }

    /// 使用原版的起播宽限、强弱语音阈值和静音窗口。
    func waitResult(since start: ContinuousClock.Instant, maximum: Duration) -> WaitResult {
        let now = ContinuousClock.now
        let elapsed = now - start
        if elapsed >= maximum { return .done }
        guard let lastSample, now - lastSample < .seconds(1) else {
            return elapsed < .milliseconds(650) && task != nil
                ? .waiting("等待音频采样") : .unavailable
        }
        let heardSpeech = lastSpeech.map { $0 >= start - .milliseconds(300) } ?? false
        let required: Duration = heardSpeech ? .milliseconds(1500) : .milliseconds(1200)
        let quiet = quietSince.map { lastSample - $0 } ?? .zero
        if !heardSpeech && elapsed < .seconds(5) { return .waiting("等待语音起播") }
        if quiet >= required { return .done }
        return .waiting(heardSpeech ? "等待语音结束" : "等待静音确认")
    }

    func toggleRecording() {
        if isRecording { finishRecording(); return }
        guard diagnostic, lastSample.map({ ContinuousClock.now - $0 < .seconds(1) }) == true else {
            recordingStatus = "检测到游戏音频后可开始录音"
            return
        }
        do {
            let writer = try AutoStoryWaveRecording()
            recording = writer
            isRecording = true
            recordingStatus = "正在录制游戏音频"
        } catch {
            recordingStatus = error.localizedDescription
        }
    }

    private func finishRecording() {
        guard let recording else { return }
        self.recording = nil
        isRecording = false
        do {
            try recording.finish()
            recordingStatus = "已保存到 \(recording.url.path)"
        } catch {
            recordingStatus = error.localizedDescription
        }
    }

    private func run(source: PlayCoverGame.WindowSource, generation activeGeneration: Int) async {
        let output = AutoStoryAudioOutput()
        let config = SCStreamConfiguration()
        config.width = 32
        config.height = 32
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 16_000
        config.channelCount = 1
        let stream = SCStream(filter: source.filter, configuration: config, delegate: output)
        let model = Bundle.main.resourceURL?.appending(path: "Recognition/StoryVoice/silero_vad.onnx").path ?? ""
        let engine = AutoStoryProcess(arguments: ["--story-vad", model])
        var started = false
        do {
            try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: output.queue)
            try await setCapture(stream, running: true)
            started = true
            var buffered = [Float]()
            for await chunk in output.samples {
                try Task.checkCancellation()
                guard activeGeneration == generation else { break }
                if let recording {
                    do { try recording.append(chunk) }
                    catch {
                        finishRecording()
                        recordingStatus = error.localizedDescription
                    }
                }
                buffered.append(contentsOf: chunk)
                var offset = 0
                while buffered.count - offset >= 512 {
                    let pcm = buffered[offset..<(offset + 512)].withUnsafeBytes { Data($0) }
                    let result = try await engine.request(Reading.self, payload: pcm)
                    try Task.checkCancellation()
                    guard activeGeneration == generation else { break }
                    update(result)
                    offset += 512
                }
                buffered.removeFirst(offset)
            }
            if !Task.isCancelled, activeGeneration == generation {
                status = "游戏音频已断开，正在重试"
                finishRecording()
            }
        } catch {
            if !Task.isCancelled, activeGeneration == generation {
                status = "无法读取游戏音频，正在重试"
                finishRecording()
            }
        }
        if started { try? await setCapture(stream, running: false) }
        await engine.close()
    }

    private func update(_ result: Reading) {
        let now = ContinuousClock.now
        if lastSample.map({ now - $0 > .milliseconds(350) }) == true {
            voiceSince = nil
            quietSince = nil
            lastSpeech = nil
        }
        lastSample = now
        if result.probability >= 0.60 {
            voiceSince = voiceSince ?? now
            if let voiceSince, now - voiceSince >= .milliseconds(160) { lastSpeech = now }
        } else {
            voiceSince = nil
        }
        if result.probability > 0.35 { quietSince = nil }
        else { quietSince = quietSince ?? now }

        guard diagnostic, now >= publishAt else { return }
        publishAt = now + .milliseconds(100)
        reading = result
        verdict = result.probability >= 0.60 ? "检测到人声" : result.probability > 0.35 ? "疑似人声" : "静音或背景声"
        if status != "正在检测游戏音频" { status = "正在检测游戏音频" }
    }

    private func setCapture(_ stream: SCStream, running: Bool) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let complete: @Sendable ((any Error)?) -> Void = { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
            if running { stream.startCapture(completionHandler: complete) }
            else { stream.stopCapture(completionHandler: complete) }
        }
    }
}
