import AppKit
import Carbon.HIToolbox
import CoreMedia
import ScreenCaptureKit
import os

/// 千音雅集单曲演奏：将游戏窗口的持续采样转换为前台六键输入。
@MainActor
enum AutoMusicGameTask {
    private static let keys = [kVK_ANSI_A, kVK_ANSI_S, kVK_ANSI_D, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L]
    private static let keyNames = ["A", "S", "D", "J", "K", "L"]
    private static let logger = Logger(subsystem: "io.bettergi.mac.prototype", category: "MusicGame")

    /// 并行识别结算界面，使演奏循环独立于低频界面检测。
    static func run(in app: NSRunningApplication, window: PlayCoverGame.WindowSource,
                    waitForResult: @escaping @MainActor () async throws -> Void, reportArmed: () -> Void) async throws {
        let size = "\(Int(window.width.rounded())) × \(Int(window.height.rounded()))"
        try Task.checkCancellation()

        let configuration = SCStreamConfiguration()
        configuration.width = MusicNoteDetector.width
        configuration.height = MusicNoteDetector.height
        configuration.scalesToFit = true
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 120)
        configuration.queueDepth = 3
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        let output = MusicFrameOutput()
        let stream = SCStream(filter: window.filter, configuration: configuration, delegate: output)
        try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: DispatchQueue(label: "BetterFI.MusicCapture", qos: .userInteractive))
        try await setCapture(stream, running: true)
        logger.notice("千音雅集已启动画面捕获，游戏窗口 \(size, privacy: .public)。")
        var result: Result<Void, any Error>?
        let observer = Task { @MainActor in
            do {
                try await waitForResult()
                result = .success(())
            } catch {
                result = .failure(error)
            }
        }
        do {
            try await play(in: app, output: output, result: { result }, reportArmed: reportArmed)
        } catch {
            observer.cancel()
            await observer.value
            if !(error is CancellationError) {
                logger.notice("千音雅集停止：\(error.localizedDescription, privacy: .public)")
            }
            try? await setCapture(stream, running: false)
            throw error
        }
        try await setCapture(stream, running: false)
    }

    /// 让 SCStream 的控制调用留在主 actor，异步等待系统的完成回调。
    private static func setCapture(_ stream: SCStream, running: Bool) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let complete: @Sendable ((any Error)?) -> Void = { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
            if running { stream.startCapture(completionHandler: complete) }
            else { stream.stopCapture(completionHandler: complete) }
        }
    }

    /// 对每个实际按下的键保留对应释放事件，保证取消、失焦和异常路径都能清理。
    private static func play(in app: NSRunningApplication, output: MusicFrameOutput,
                             result: () -> Result<Void, any Error>?, reportArmed: () -> Void) async throws {
        guard let source = CGEventSource(stateID: .combinedSessionState) else {
            throw PlayCoverGame.failure("系统无法创建演奏键盘事件。")
        }
        let started = ContinuousClock.now
        var lastFrame = started
        var detector = MusicNoteDetector()
        var releases: [Int: CGEvent] = [:]
        var brightest = [UInt8](repeating: 0, count: keys.count)
        var receivedFrames = 0
        var postedKeys = 0
        defer {
            for event in releases.values { release(event, in: app) }
            logger.notice("千音雅集处理了 \(receivedFrames) 帧，发送 \(postedKeys) 次按下事件。")
        }

        while true {
            try Task.checkCancellation()
            if let completed = result() { return try completed.get() }
            guard PlayCoverGame.isForeground(app) else {
                throw PlayCoverGame.failure("原神已失焦，自动演奏已停止。")
            }
            switch output.takeLatest() {
            case let .frame(blue, time):
                lastFrame = time
                let now = ContinuousClock.now
                if time.duration(to: now) < .milliseconds(100) {
                    receivedFrames += 1
                    let wasArmed = detector.isArmed
                    if !wasArmed {
                        for index in brightest.indices { brightest[index] = max(brightest[index], blue[index]) }
                    }
                    for transition in detector.update(blue: blue, at: started.duration(to: now)) {
                        switch transition {
                        case let .press(index):
                            guard PlayCoverGame.isForeground(app) else {
                                throw PlayCoverGame.failure("原神已失焦，自动演奏已停止。")
                            }
                            let key = CGKeyCode(keys[index])
                            guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
                                  let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else {
                                throw PlayCoverGame.failure("系统无法创建演奏键盘事件。")
                            }
                            down.flags = []
                            up.flags = []
                            releases[index] = up
                            down.post(tap: .cghidEventTap)
                            postedKeys += 1
                        case let .release(index):
                            if let event = releases.removeValue(forKey: index) { release(event, in: app) }
                        }
                    }
                    if !wasArmed && detector.isArmed {
                        logger.notice("千音雅集六键已就绪，开始演奏。")
                        reportArmed()
                    }
                }
            case let .stopped(reason):
                throw PlayCoverGame.failure(reason)
            case nil:
                break
            }

            let now = ContinuousClock.now
            guard lastFrame.duration(to: now) < .seconds(1) else {
                throw PlayCoverGame.failure("持续未收到游戏画面，已停止自动演奏。")
            }
            guard detector.isArmed || started.duration(to: now) < .seconds(8) else {
                let missing = detector.missingIdleLanes.map { "\(keyNames[$0])=\(brightest[$0])" }.joined(separator: "、")
                throw PlayCoverGame.failure("判定点就绪超时。未检测到空闲亮点的键及蓝色峰值：\(missing)。")
            }
            try await Task.sleep(for: .milliseconds(4))
        }
    }

    private static func release(_ event: CGEvent, in app: NSRunningApplication) {
        event.timestamp = DispatchTime.now().uptimeNanoseconds
        if PlayCoverGame.isForeground(app) { event.post(tap: .cghidEventTap) }
        else if !app.isTerminated { event.postToPid(app.processIdentifier) }
    }
}
