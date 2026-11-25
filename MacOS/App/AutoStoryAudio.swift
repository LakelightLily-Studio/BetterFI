import CoreMedia
import Foundation
import Observation
@preconcurrency import ScreenCaptureKit
import os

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
    private(set) var status = "等待原神进程"
    private(set) var decision = "当前没有等待选项"
    private(set) var recordingStatus = "未录音"
    private(set) var isRecording = false
    @ObservationIgnored private var recording: AutoStoryWaveRecording?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var processID: pid_t?
    @ObservationIgnored private var endingTask: Task<Void, Never>?
    @ObservationIgnored private var startedAt: ContinuousClock.Instant?
    private let logger = Logger(subsystem: "io.bettergi.mac.prototype", category: "AutoStoryAudio")
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var retryAt = ContinuousClock.now
    @ObservationIgnored private var lastSample: ContinuousClock.Instant?
    @ObservationIgnored private var voiceSince: ContinuousClock.Instant?
    @ObservationIgnored private var lastSpeech: ContinuousClock.Instant?
    @ObservationIgnored private var quietSince: ContinuousClock.Instant?
    @ObservationIgnored private var publishAt = ContinuousClock.now
    @ObservationIgnored private var diagnostic = false

    /// 音频按进程持续采集，切换全屏空间、失焦和窗口缩放不会中断诊断。
    func reconcile(processID: pid_t?, diagnostics: Bool) {
        diagnostic = diagnostics
        if !diagnostics { finishRecording() }
        guard let processID else {
            stop()
            if status != "等待原神进程" { status = "等待原神进程" }
            return
        }
        if self.processID != processID {
            stop()
            self.processID = processID
        }
        let now = ContinuousClock.now
        if task != nil, let lastActivity = lastSample ?? startedAt {
            if now - lastActivity >= .seconds(8) {
                stop()
                self.processID = processID
                retryAt = now + .seconds(3)
                status = "原神音频采样中断，正在重试"
                logger.notice("游戏音频采样超时，进程 \(processID)。")
            } else if now - lastActivity >= .seconds(1), status != "等待原神输出音频" {
                status = "等待原神输出音频"
                reading = nil
                verdict = "等待游戏音频"
            }
        }
        guard task == nil, now >= retryAt else { return }
        generation += 1
        let activeGeneration = generation
        let previous = endingTask
        endingTask = nil
        resetActivity()
        startedAt = now
        status = "正在连接游戏音频"
        task = Task {
            await previous?.value
            if !Task.isCancelled { await run(processID: processID, generation: activeGeneration) }
            if activeGeneration == generation {
                task = nil
                startedAt = nil
                retryAt = .now + .seconds(3)
            }
        }
    }

    /// 取消采样、清空等待判据并完成已开启的录音。
    func stop() {
        if task != nil || processID != nil {
            generation += 1
            if let task {
                task.cancel()
                endingTask = task
            }
            task = nil
            processID = nil
            startedAt = nil
            retryAt = .now
            resetActivity()
        }
        finishRecording()
    }

    private func resetActivity() {
        lastSample = nil
        lastSpeech = nil
        voiceSince = nil
        quietSince = nil
        reading = nil
        verdict = "等待游戏音频"
    }

    func report(_ text: String) {
        if diagnostic, decision != text { decision = text }
    }

    /// 使用原版的起播宽限、强弱语音阈值和静音窗口。
    func waitResult(since start: ContinuousClock.Instant, maximum: Duration,
                    speechStartGrace: Duration = .seconds(5)) -> WaitResult {
        let now = ContinuousClock.now
        let elapsed = now - start
        if elapsed >= maximum { return .done }
        guard let lastSample, now - lastSample < .seconds(1) else {
            return elapsed < .seconds(2) && task != nil
                ? .waiting("等待音频采样") : .unavailable
        }
        let heardSpeech = lastSpeech.map { $0 >= start - .milliseconds(300) } ?? false
        let required: Duration = heardSpeech ? .milliseconds(1500) : .milliseconds(1200)
        let quiet = quietSince.map { lastSample - $0 } ?? .zero
        if !heardSpeech && elapsed < speechStartGrace { return .waiting("等待语音起播") }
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

    private func run(processID: pid_t, generation activeGeneration: Int) async {
        let output = AutoStoryAudioOutput()
        do {
            if #available(macOS 14.2, *) {
                let tap = AutoStoryProcessTap()
                do {
                    try await tap.start(processID: processID, output: output)
                    try await analyze(output, generation: activeGeneration)
                } catch {
                    await tap.close()
                    throw error
                }
                await tap.close()
            } else {
                // macOS 14.0–14.1 使用应用过滤器，避免诊断依赖一扇可见窗口。
                try await analyzeApplicationAudio(processID: processID, output: output, generation: activeGeneration)
            }
        } catch {
            guard !Task.isCancelled, activeGeneration == generation else { return }
            status = error.localizedDescription
            reading = nil
            verdict = "游戏音频不可用"
            finishRecording()
            logger.error("游戏进程 \(processID) 的音频采集失败：\(error.localizedDescription, privacy: .public)")
        }
    }

    private func analyzeApplicationAudio(processID: pid_t, output: AutoStoryAudioOutput, generation: Int) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let app = content.applications.first(where: { $0.processID == processID }),
              let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first
        else { throw PlayCoverGame.failure("暂时找不到可采集音频的原神进程。") }
        try Task.checkCancellation()
        let filter = SCContentFilter(display: display, including: [app], exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 16_000
        config.channelCount = 1
        let stream = SCStream(filter: filter, configuration: config, delegate: output)
        try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: output.queue)
        try await setCapture(stream, running: true)
        do {
            try await analyze(output, generation: generation)
        } catch {
            try? await setCapture(stream, running: false)
            throw error
        }
        try? await setCapture(stream, running: false)
    }

    private func analyze(_ output: AutoStoryAudioOutput, generation activeGeneration: Int) async throws {
        let model = Bundle.main.resourceURL?.appending(path: "Recognition/StoryVoice/silero_vad.onnx").path ?? ""
        let engine = AutoStoryProcess(arguments: ["--story-vad", model])
        var buffered = [Float]()
        do {
            for try await chunk in output.samples {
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
        } catch {
            await engine.close()
            throw error
        }
        await engine.close()
    }

    private func update(_ result: Reading) {
        let now = ContinuousClock.now
        if lastSample.map({ now - $0 > .milliseconds(350) }) == true {
            voiceSince = nil
            quietSince = nil
            lastSpeech = nil
        }
        if lastSample == nil { logger.notice("已收到原神音频并完成首帧 Silero 推理。") }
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
