import AppKit
import Carbon.HIToolbox
import CoreMedia
import ScreenCaptureKit
import os

@MainActor
enum AutoMusicGameTask {
    private static let keys = [kVK_ANSI_A, kVK_ANSI_S, kVK_ANSI_D, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L]
    private static let keyNames = ["A", "S", "D", "J", "K", "L"]
    private static let log = OSLog(subsystem: "io.bettergi.mac.prototype", category: "MusicGame")
    private static let logger = Logger(log)

    static func runNative(in app: NSRunningApplication, album: FaritoneRouteTelemetry.AlbumRequest?,
                          background: @MainActor () -> Bool,
                          report: @MainActor (String) -> Void) async throws {
        let session = FaritoneRouteTelemetry()
        do {
            logger.notice("千音雅集正在订阅 Faritone，原神 PID=\(app.processIdentifier)。")
            try await session.startMusic(expectedPID: app.processIdentifier, album: album, background: background())
            report(album == nil ? "Faritone 已连接。请开始单人六轨演奏。" : "Faritone 正在确认主题专辑和曲目…")
            try await playNative(in: app, session: session, album: album != nil, background: background, report: report)
        } catch {
            if !(error is CancellationError) {
                logger.notice("千音雅集 Faritone 停止：\(error.localizedDescription, privacy: .public)")
            }
            await session.close()
            throw error
        }
        await session.close()
    }

    private static func playNative(in app: NSRunningApplication, session: FaritoneRouteTelemetry, album: Bool,
                                   background: @MainActor () -> Bool,
                                   report: @MainActor (String) -> Void) async throws {
        var armed = false
        var label = "千音雅集"
        var lastMessage = ""
        var lastPhase: FaritoneRouteTelemetry.MusicHits.Phase?
        var start = ContinuousClock.now
        var pausedAt: ContinuousClock.Instant?
        while album || pausedAt != nil || ContinuousClock.now - start < .seconds(600) {
            try Task.checkCancellation()
            guard album || armed || pausedAt != nil || ContinuousClock.now - start < .seconds(90) else {
                throw PlayCoverGame.failure("Faritone 未读到演奏中的千音雅集六轨谱面，请进入单人垂落模式后重试。")
            }
            let hits = try await session.nextMusic(background: background())
            try Task.checkCancellation()
            guard !app.isTerminated else { throw PlayCoverGame.failure("原神已退出，自动演奏已停止。") }
            guard let hits else { continue }
            if hits.phase == .paused && hits.binding == "foreground" {
                if pausedAt == nil {
                    pausedAt = .now
                    report("千音雅集已暂停操作。请切回原神，或在启动页开启「后台运行」。")
                }
                continue
            }
            if let since = pausedAt {
                start += ContinuousClock.now - since
                pausedAt = nil
                lastMessage = ""
                report(armed ? "\(label) · 演奏中 · Faritone" : "千音雅集已恢复，等待演奏。")
            }
            if hits.phase != lastPhase {
                lastPhase = hits.phase
                logger.notice("千音雅集 Faritone 状态=\(hits.phase.rawValue, privacy: .public)。")
            }
            switch hits.phase {
            case .album:
                guard album, let level = hits.difficulty, let difficulty = MusicAlbumSettings.Difficulty.allCases.first(where: { $0.scoreIndex == level }),
                      let index = hits.index, let total = hits.total, (0...100).contains(total), (0...total).contains(index) else {
                    throw PlayCoverGame.failure("Faritone 专辑进度无效。")
                }
                armed = false
                if index > 0, let title = hits.title, !title.isEmpty { label = "\(index)/\(total) · \(title) · \(difficulty.rawValue)" }
                let stage = ["list": "确认专辑", "difficulty": "选择难度", "confirm": "核对难度", "play": "等待开曲",
                             "result": "等待结算", "return": "返回专辑", "next": "切换曲目"][hits.binding ?? ""] ?? "准备中"
                let message = "\(label) · \(stage) · 已演奏 \(hits.played ?? 0)，跳过 \(hits.skipped ?? 0)"
                if message != lastMessage {
                    report(message)
                    logger.notice("\(message, privacy: .public)")
                    lastMessage = message
                }
            case .waiting, .paused:
                continue
            case .finished:
                if album {
                    guard hits.binding == "done", let played = hits.played, let skipped = hits.skipped else {
                        throw PlayCoverGame.failure("Faritone 未确认专辑已完成。")
                    }
                    report("千音雅集专辑结束，演奏 \(played) 首，跳过 \(skipped) 首。")
                    return
                }
                if armed { report("千音雅集乐曲已结算。"); return }
            case .ended:
                throw PlayCoverGame.failure("千音雅集已退出演奏页面。")
            case .unsupported:
                switch hits.binding {
                case "multiplayer":
                    throw PlayCoverGame.failure("Faritone 仅支持单人演奏，请退出多人模式。")
                case "track_count":
                    throw PlayCoverGame.failure("当前谱面不是六轨，请选择 A S D J K L 六键谱面。")
                case "multiple_contexts":
                    throw PlayCoverGame.failure("Faritone 读到多个演奏页面，请返回选曲页后重试。")
                case "note_timing":
                    throw PlayCoverGame.failure("Faritone 读到空谱面或异常音符时间，已停止演奏。")
                default:
                    let detail = hits.binding.map { "（\($0)）" } ?? "，请检查插件版本"
                    throw PlayCoverGame.failure("Faritone 无法验证原生谱面\(detail)。")
                }
            case .unavailable:
                if let reason = hits.binding, let message = [
                    "album_required": "请进入千音雅集的中文主题专辑，停在「前往演奏」页后重新启动。",
                    "album_transition": "专辑页面未按预期切换，已停止以避免重复点击。",
                    "album_changed": "专辑或曲目总数已改变，任务已停止。",
                    "song_changed": "当前曲目与专辑进度不符，任务已停止。",
                    "album_button": "原生按钮不可操作，已停止。",
                    "result_mismatch": "结算页的曲目或难度不符，已停止。",
                    "music_input": "原生按键提交失败，演奏已停止。"
                ][reason] { throw PlayCoverGame.failure("\(label)：\(message)") }
                let detail = hits.binding.map { "（\($0)）" } ?? ""
                throw PlayCoverGame.failure("Faritone 的千音雅集原生读数暂不可用\(detail)。")
            case .playing:
                if !armed {
                    armed = true
                    report("\(label) · 演奏中 · Faritone")
                    logger.notice("千音雅集已由 Faritone 在游戏进程内演奏。")
                }
            }
        }
        throw PlayCoverGame.failure("等待千音雅集结算超时。")
    }

    /// 并行识别结算界面，使演奏循环独立于低频界面检测。
    static func run(in app: NSRunningApplication, window: PlayCoverGame.WindowSource, marker: MusicPlayMarker,
                    waitForResult: @escaping @MainActor (MusicFrameOutput) async throws -> Void,
                    reportArmed: () -> Void) async throws {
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
        let output = MusicFrameOutput(marker: marker)
        let stream = SCStream(filter: window.filter, configuration: configuration, delegate: output)
        try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: DispatchQueue(label: "BetterFI.MusicCapture", qos: .userInteractive))
        try await setCapture(stream, running: true)
        logger.notice("千音雅集已启动画面捕获，游戏窗口 \(size, privacy: .public)。")
        let observer = Task { @MainActor in
            do {
                try await waitForResult(output)
                output.finish()
            } catch {
                output.finish(throwing: error)
            }
        }
        do {
            try await play(in: app, output: output, reportArmed: reportArmed)
        } catch {
            output.finish()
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

    private static func makeKeyEvents() throws -> [(down: CGEvent, up: CGEvent)] {
        guard let source = CGEventSource(stateID: .combinedSessionState) else {
            throw PlayCoverGame.failure("系统无法创建演奏键盘事件。")
        }
        return try keys.map { code -> (down: CGEvent, up: CGEvent) in
            let key = CGKeyCode(code)
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else {
                throw PlayCoverGame.failure("系统无法创建演奏键盘事件。")
            }
            down.flags = []
            up.flags = []
            down.setIntegerValueField(.eventSourceUserData, value: PlayCoverGame.syntheticInputTag)
            up.setIntegerValueField(.eventSourceUserData, value: PlayCoverGame.syntheticInputTag)
            return (down, up)
        }
    }

    /// 对每个实际按下的键保留对应释放事件，保证取消、失焦和异常路径都能清理。
    private static func play(in app: NSRunningApplication, output: MusicFrameOutput, reportArmed: () -> Void) async throws {
        let events = try makeKeyEvents()
        let started = ContinuousClock.now
        var detector = MusicNoteDetector()
        var held = [Bool](repeating: false, count: keys.count)
        var brightest = [UInt8](repeating: 0, count: keys.count)
        var receivedFrames = 0
        var lateFrames = 0
        var totalAge: Duration = .zero
        var postedKeys = 0
        var missingMarkerFrames = 0
        var armingSince = started
        var lastFrameNumber = 0
        var droppedFrames = 0

        func releaseHeldKeys(reason: String) {
            for index in held.indices where held[index] {
                let route = release(events[index].up, in: app)
                logger.debug("千音雅集清理（\(reason, privacy: .public)），预期=\(keyNames[index], privacy: .public)↑，实际=\(route, privacy: .public)。")
                held[index] = false
            }
        }

        let watchdog = Task { @MainActor in
            while !Task.isCancelled, !output.isFinished {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                if !PlayCoverGame.isForeground(app) {
                    output.finish(throwing: PlayCoverGame.failure("原神已失焦，自动演奏已停止。"))
                } else if !output.isReceiving {
                    output.finish(throwing: PlayCoverGame.failure("持续未收到游戏画面，已停止自动演奏。"))
                } else if !detector.isArmed, ContinuousClock.now - armingSince >= .seconds(8) {
                    let missing = detector.missingIdleLanes.map { "\(keyNames[$0])=\(brightest[$0])" }.joined(separator: "、")
                    output.finish(throwing: PlayCoverGame.failure("判定点就绪超时。未检测到空闲亮点的键及蓝色峰值：\(missing)。"))
                }
            }
        }
        defer {
            watchdog.cancel()
            releaseHeldKeys(reason: "演奏结束")
            let average = (totalAge / max(1, receivedFrames)).components
            let meanAge = average.seconds * 1000 + average.attoseconds / 1_000_000_000_000_000
            logger.notice("千音雅集处理了 \(receivedFrames) 帧，发送 \(postedKeys) 次按下事件，平均帧龄 \(meanAge) 毫秒，丢弃过期帧 \(lateFrames) 张，缓冲区跳过 \(droppedFrames) 张。")
        }

        for try await frame in output.frames {
            try Task.checkCancellation()
            guard !output.isFinished else { continue }
            guard PlayCoverGame.isForeground(app) else {
                throw PlayCoverGame.failure("原神已失焦，自动演奏已停止。")
            }
            let now = ContinuousClock.now
            let age = now - frame.displayedAt
            let gap = frame.number - lastFrameNumber - 1
            droppedFrames += gap
            lastFrameNumber = frame.number
            guard age < .milliseconds(70) else {
                lateFrames += 1
                logger.debug("千音雅集帧#\(frame.number) 帧龄=\(milliseconds(age), format: .fixed(precision: 1))ms 跳帧=\(gap) 画面已过期，预期=无 实际=无。")
                continue
            }
            if frame.samples.isEmpty {
                missingMarkerFrames += 1
                logger.debug("千音雅集帧#\(frame.number) 帧龄=\(milliseconds(age), format: .fixed(precision: 1))ms 跳帧=\(gap) 未匹配演奏标记（连续 \(missingMarkerFrames) 帧），暂停判定。")
                if missingMarkerFrames == 2 {
                    releaseHeldKeys(reason: "演奏标记丢失")
                    detector = MusicNoteDetector()
                    armingSince = now
                }
                continue
            }
            missingMarkerFrames = 0
            receivedFrames += 1
            totalAge += age
            let wasArmed = detector.isArmed
            if !wasArmed {
                for index in brightest.indices { brightest[index] = max(brightest[index], frame.samples[index].center) }
            }
            let tracing = log.isEnabled(type: .debug)
            var observations: [MusicNoteDetector.Observation]? = tracing ? [] : nil
            var actual: [String]? = tracing ? [] : nil
            let transitions = detector.update(samples: frame.samples, at: now - started,
                                              displayedAt: frame.displayedAt - started, observations: &observations)
            for transition in transitions {
                switch transition {
                case let .press(index):
                    let route = press(events[index].down, in: app)
                    held[index] = true
                    postedKeys += 1
                    actual?.append("\(keyNames[index])↓(\(route))")
                case let .release(index):
                    let route = release(events[index].up, in: app)
                    held[index] = false
                    actual?.append("\(keyNames[index])↑(\(route))")
                }
            }
            if let observations, let actual {
                trace(frame, since: started, age: age, gap: gap, observations: observations,
                      expected: transitions, actual: actual, held: held)
            }
            if !wasArmed && detector.isArmed {
                logger.notice("千音雅集六键已就绪，开始演奏。")
                reportArmed()
            }
        }
        try Task.checkCancellation()
    }

    /// 事件提交后记录结果，以帧号、演奏时间和六轨判定依据关联。
    private static func trace(_ frame: MusicFrameOutput.Frame, since started: ContinuousClock.Instant,
                              age: Duration, gap: Int, observations: [MusicNoteDetector.Observation],
                              expected: [MusicNoteDetector.Transition], actual: [String], held: [Bool]) {
        let time = milliseconds(frame.displayedAt - started)
        let actions = expected.map { transition in
            switch transition {
            case let .press(index): "\(keyNames[index])↓"
            case let .release(index): "\(keyNames[index])↑"
            }
        }
        let heldKeys = held.indices.compactMap { held[$0] ? keyNames[$0] : nil }
        let actionText = actions.isEmpty ? "无" : actions.joined(separator: " ")
        let actualText = actual.isEmpty ? "无" : actual.joined(separator: " ")
        let heldText = heldKeys.isEmpty ? "无" : heldKeys.joined(separator: " ")
        logger.debug("千音雅集帧#\(frame.number) 演奏时间=\(time, format: .fixed(precision: 1))ms 帧龄=\(milliseconds(age), format: .fixed(precision: 1))ms 跳帧=\(gap) 预期=\(actionText, privacy: .public) 实际=\(actualText, privacy: .public) 按住=\(heldText, privacy: .public)")
        let lanes = observations.enumerated().map { index, observation in
            describeLane(key: keyNames[index], sample: frame.samples[index], observation: observation)
        }.joined(separator: " | ")
        logger.debug("千音雅集帧#\(frame.number) 音符与蓝值（上/中/下） \(lanes, privacy: .public)")
    }

    /// 记录判定位置和采样值，便于把中心变暗与真正的跨线信号区分开。
    private static func describeLane(key: String, sample: MusicNoteDetector.Sample,
                                     observation: MusicNoteDetector.Observation) -> String {
        let blue = "\(bandText(sample.leading))/\(sample.center)/\(bandText(sample.trailing))"
        let idle = observation.idle
        let baseline = "\(bandText(idle.leading))/\(idle.center)/\(bandText(idle.trailing))"
        guard let note = observation.evidence else { return "\(key) 校准 蓝=\(blue) 基准=\(baseline)" }
        let signals = [(note.leading, "上"), (note.center, "中"), (note.trailing, "下"),
                       (note.crossed, "跨线"), (note.sustained, "长按"),
                       (note.waitingForBody, "等长音主体"),
                       (note.fadingTogether, "同步变暗")].compactMap { $0.0 ? $0.1 : nil }
        let position = signals.isEmpty ? "空闲" : signals.joined(separator: "+")
        return "\(key) \(position) 蓝=\(blue) 基准=\(baseline) 阈=\(note.pressBelow)/\(note.releaseAt)"
    }

    /// 四个值依次对应离判定线 7、12、22、34 像素的采样。
    private static func bandText(_ band: SIMD4<UInt8>) -> String {
        "\(band[0]),\(band[1]),\(band[2]),\(band[3])"
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15
    }

    private static func press(_ event: CGEvent, in app: NSRunningApplication) -> String {
        event.timestamp = DispatchTime.now().uptimeNanoseconds
        if PlayCoverGame.isForeground(app) {
            event.post(tap: .cghidEventTap)
            return "HID"
        } else if !app.isTerminated {
            event.postToPid(app.processIdentifier)
            return "PID"
        }
        return "游戏已退出，未发出"
    }

    /// 返回实际选择的投递路径。Quartz 发出事件后没有游戏接收回执。
    private static func release(_ event: CGEvent, in app: NSRunningApplication) -> String {
        event.timestamp = DispatchTime.now().uptimeNanoseconds
        if PlayCoverGame.isForeground(app) {
            event.post(tap: .cghidEventTap)
            return "HID"
        }
        if !app.isTerminated {
            event.postToPid(app.processIdentifier)
            return "PID"
        }
        return "游戏已退出，未发出"
    }
}
