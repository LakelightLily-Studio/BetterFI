import AppKit
import os

/// 独立识别任务只保留最新帧，地图求解不会阻塞拾取、剧情或快速传送。
@MainActor
final class MapMaskTrigger {
    private struct Result: Decodable, Sendable {
        enum Status: String, Decodable, Sendable {
            case disabled = "Disabled"
            case bigMap = "BigMap"
            case otherInterface = "OtherInterface"
            case mainHUDNotFound = "MainHudNotFound"
            case terrainNotFound = "TerrainNotFound"
            case located = "Located"
            case tracked = "Tracked"
        }

        let map: MapScreenBounds?
        let mini: MapMaskProjection.MiniViewport?
        let status: Status
        let content: MapMaskProjection.MiniViewport.Area?

        /// 地形未定位也可能是在等待重搜，同一张静止帧仍需再次送去识别。
        var canReuseOnUnchangedImage: Bool { status != .terrainNotFound }
    }

    private struct Frame {
        let image: CGImage
        let native: Bool
        let surfaceContent: CGRect?
        let displayedAt: ContinuousClock.Instant
        let repeated: Bool
        let app: NSRunningApplication
        let windowID: CGWindowID
        let windowSize: CGSize
        let generation: UInt64
        let isCurrent: @MainActor () -> Bool
    }

    private struct Recognition {
        let image: CGImage
        let command: MapRecognitionWorker.Command
        let result: Result
        let surfaceContent: CGRect?
        let recognizedArea: CGRect
        let capturedContent: CGRect
    }

    private enum MiniMapStatus: String {
        case noData = "点位数据尚未加载或未选中点位"
        case mainHUDNotFound = "派蒙模板未命中"
        case terrainNotFound = "主界面已识别，地形未定位"
        case otherInterface = "已离开小地图场景"
        case expired = "定位结果超龄"
        case captureChanged = "截图会话已失效"
        case noPoints = "已定位，视口内无可见点位"
        case visible = "已定位"
    }

    private let model: MapMaskModel
    private let overlay: MapMaskOverlay
    private let worker = MapRecognitionWorker(scene: .teyvat, method: "SIFT")
    private let logger = Logger(subsystem: "io.bettergi.mac.prototype", category: "MapMask")
    private var nextSampleAt = ContinuousClock.now
    private var pending: Frame?
    private var task: Task<Void, Never>?
    private var lastError: String?
    private var lastRecognition: Recognition?
    private var lastMiniMapStatus: MiniMapStatus?
    private var lastMiniMapFixAt: ContinuousClock.Instant?
    private var reportedTerrainTracking = false
    private var preparedMiniMap = false
    private var streamGeneration: UInt64?
    private var latestFrame: Frame?
    private var generation: UInt64 = 0
    private var viewClient: FaritoneRouteTelemetry?
    private var usingNativeView: Bool?

    init(model: MapMaskModel, overlay: MapMaskOverlay) {
        self.model = model
        self.overlay = overlay
    }

    func submit(_ image: CGImage, surfaceContent: CGRect?, at displayedAt: ContinuousClock.Instant, repeated: Bool,
                streamGeneration: UInt64?, native: Bool, app: NSRunningApplication, windowID: CGWindowID, windowSize: CGSize,
                isCurrent: @escaping @MainActor () -> Bool) {
        if self.streamGeneration != streamGeneration || latestFrame?.native != native {
            reset(captureChanged: true)
            self.streamGeneration = streamGeneration
        }
        if !repeated { overlay.noteNewFrame() }
        let now = ContinuousClock.now
        let frame = Frame(image: image, native: native, surfaceContent: surfaceContent, displayedAt: displayedAt, repeated: repeated,
                          app: app, windowID: windowID, windowSize: windowSize, generation: generation, isCurrent: isCurrent)
        latestFrame = frame
        guard now - displayedAt < .milliseconds(650) else { return }
        // 有一帧已经排队时，后续画面替换它，但不额外增加一次识别。
        if pending != nil {
            pending = frame
            return
        }
        guard now >= nextSampleAt else { return }
        if native {
            nextSampleAt = now + .milliseconds(75)
        } else if preparedMiniMap || !model.miniMapEnabled {
            // 单帧丢失时维持跟踪频率，让下一帧在浮窗过期前有机会恢复定位。
            let tracking = lastMiniMapFixAt.map { now - $0 < .milliseconds(400) } ?? false
            let retrying = lastRecognition?.result.status == .terrainNotFound
            nextSampleAt = now + .milliseconds(tracking || retrying ? 75 : 180)
        }
        pending = frame
        startIfNeeded()
    }

    func reset(captureChanged: Bool = false) {
        // 切换捕获流时使旧帧失效，仍让子进程完成首次特征加载。
        if captureChanged, model.miniMapEnabled, let latestFrame {
            reportMiniMap(.captureChanged, image: latestFrame.image)
        }
        generation &+= 1
        if let viewClient {
            self.viewClient = nil
            Task { await viewClient.close() }
        }
        usingNativeView = nil
        pending = nil
        latestFrame = nil
        streamGeneration = nil
        overlay.hide()
        lastRecognition = nil
        lastMiniMapStatus = nil
        lastMiniMapFixAt = nil
        reportedTerrainTracking = false
        nextSampleAt = .now
    }

    func close() async {
        reset()
        task?.cancel()
        await task?.value
        await worker.close()
    }

    private func startIfNeeded() {
        guard task == nil, pending != nil else { return }
        task = Task {
            while !Task.isCancelled, let frame = pending {
                pending = nil
                do {
                    if frame.native, try await renderNative(frame) {
                        lastError = nil
                        continue
                    }
                    if model.miniMapEnabled, !preparedMiniMap {
                        // 预热时 submit 持续替换待处理帧。等索引就绪后，从最新画面开始识别。
                        try await worker.prepareMiniMapMask()
                        preparedMiniMap = true
                        lastError = nil
                        nextSampleAt = .now
                        pending = pending ?? frame
                        continue
                    }
                    try await process(frame)
                    lastError = nil
                } catch {
                    guard !Task.isCancelled else { break }
                    preparedMiniMap = false
                    guard frame.generation == generation else { continue }
                    if frame.isCurrent() {
                        if frame.native { overlay.hide() }
                        else { overlay.missedRecognition() }
                    }
                    if lastError != error.localizedDescription {
                        lastError = error.localizedDescription
                        logger.error("\(error.localizedDescription, privacy: .public)")
                    }
                    nextSampleAt = .now + .seconds(1)
                    pending = nil
                }
            }
            task = nil
            startIfNeeded()
        }
    }

    private func renderNative(_ frame: Frame) async throws -> Bool {
        guard frame.generation == generation, frame.isCurrent() else { return true }
        guard !model.points.isEmpty else { overlay.hide(); return true }
        let client = viewClient ?? FaritoneRouteTelemetry()
        viewClient = client
        let view = try await client.mapView(expectedPID: frame.app.processIdentifier)
        try Task.checkCancellation()
        guard frame.generation == generation, frame.isCurrent() else { return true }
        guard let window = PlayCoverGame.windowBounds(frame.windowID, processID: frame.app.processIdentifier),
              window.size == frame.windowSize else { overlay.hide(); return true }
        if usingNativeView != (view != nil) {
            usingNativeView = view != nil
            lastRecognition = nil
            lastMiniMapFixAt = nil
            overlay.hide()
            if view == nil { logger.notice("Faritone 暂无地图几何或标定，使用原版识图。") }
        }
        guard let view else { return false }
        switch view {
        case .big(let bounds):
            overlay.render(area: MapMaskProjection.fullArea, isMiniMap: false, app: frame.app, windowID: frame.windowID,
                           windowBounds: window, isCurrent: frame.isCurrent, project: bounds.project)
        case .mini(let mini) where model.miniMapEnabled:
            overlay.render(area: mini.area.inContent(MapMaskProjection.fullArea), isMiniMap: true,
                           app: frame.app, windowID: frame.windowID, windowBounds: window,
                           isCurrent: frame.isCurrent, project: mini.project)
        default:
            overlay.hide()
        }
        return true
    }

    private func process(_ frame: Frame) async throws {
        guard frame.generation == generation, frame.isCurrent() else { return }
        guard ContinuousClock.now - frame.displayedAt < .milliseconds(650) else { return }
        guard !model.points.isEmpty else {
            overlay.hide()
            if model.miniMapEnabled { reportMiniMap(.noData, image: frame.image) }
            return
        }
        let command: MapRecognitionWorker.Command = model.miniMapEnabled ? .mapMaskWithMiniMap : .mapMask
        let recognition: Recognition
        if let cached = lastRecognition, cached.image === frame.image, cached.command == command,
           cached.surfaceContent == frame.surfaceContent, cached.result.canReuseOnUnchangedImage {
            recognition = cached
        } else {
            recognition = try await recognize(frame, command: command)
        }
        try Task.checkCancellation()
        guard frame.generation == generation else { return }
        guard frame.isCurrent() else {
            if model.miniMapEnabled { reportMiniMap(.captureChanged, image: frame.image) }
            return
        }
        guard !model.points.isEmpty,
              let window = PlayCoverGame.windowBounds(frame.windowID, processID: frame.app.processIdentifier),
              window.size == frame.windowSize else {
            overlay.hide()
            return
        }
        // 特征首次加载可能超时。保留识别结果，供取帧器确认仍是同一张静止画面时复用。
        lastRecognition = recognition
        let now = ContinuousClock.now
        let age = now - frame.displayedAt
        let gameArea = recognition.result.content?.inContent(recognition.recognizedArea) ?? recognition.recognizedArea
        if recognition.result.status == .bigMap || recognition.result.status == .otherInterface {
            if age < .milliseconds(800) { lastMiniMapFixAt = nil }
            if model.miniMapEnabled { reportMiniMap(.otherInterface, image: frame.image) }
        }
        if let map = recognition.result.map, age < .milliseconds(800) {
            let area = MapMaskProjection.windowArea(of: gameArea, capturedContent: recognition.capturedContent)
            overlay.render(area: area, isMiniMap: false,
                           app: frame.app, windowID: frame.windowID, windowBounds: window,
                           isCurrent: frame.isCurrent, project: map.project)
        } else if model.miniMapEnabled, let mini = recognition.result.mini {
            // 取帧器仍在重复同一张图时，识别结果对应的就是当前画面。
            let confirmedAt: ContinuousClock.Instant?
            if let latestFrame, latestFrame.repeated, latestFrame.image === frame.image,
               latestFrame.surfaceContent == frame.surfaceContent, latestFrame.windowID == frame.windowID,
               latestFrame.windowSize == frame.windowSize {
                confirmedAt = latestFrame.displayedAt
            } else {
                confirmedAt = nil
            }
            let miniAge = now - (confirmedAt ?? frame.displayedAt)
            // 移动时即使识别正确，延迟太久的结果也会偏离当前位置。
            guard miniAge < .milliseconds(200) else {
                reportMiniMap(.expired, image: frame.image, age: miniAge)
                // 子进程已记住这个位置，下一张新帧可用局部匹配复核。
                nextSampleAt = .now
                return
            }
            lastMiniMapFixAt = now
            nextSampleAt = min(nextSampleAt, now + .milliseconds(75))
            if recognition.result.status == .tracked, !reportedTerrainTracking {
                reportedTerrainTracking = true
                logger.notice("小地图特征短暂漏识，已由当前帧地形复核恢复。")
            }
            let area = MapMaskProjection.windowArea(of: mini.area.inContent(gameArea),
                                                   capturedContent: recognition.capturedContent)
            let count = overlay.render(area: area, isMiniMap: true,
                                       app: frame.app, windowID: frame.windowID, windowBounds: window,
                                       stableFrame: confirmedAt != nil,
                                       isCurrent: frame.isCurrent, project: mini.project)
            reportMiniMap(count == 0 ? .noPoints : .visible, image: frame.image, markers: count)
        } else if recognition.result.status == .bigMap || recognition.result.status == .otherInterface {
            if age < .milliseconds(800) { overlay.hide() }
        } else {
            overlay.missedRecognition()
            if model.miniMapEnabled {
                switch recognition.result.status {
                case .mainHUDNotFound: reportMiniMap(.mainHUDNotFound, image: frame.image)
                case .terrainNotFound: reportMiniMap(.terrainNotFound, image: frame.image)
                default: break
                }
            }
        }
    }

    private func recognize(_ frame: Frame, command: MapRecognitionWorker.Command) async throws -> Recognition {
        let fullArea = MapMaskProjection.fullArea
        let content = MapCaptureContent.cropWindowSurface(frame.image, reportedContent: frame.surfaceContent,
                                                         windowSize: frame.windowSize)
        var cropped: Recognition?
        if content.image !== frame.image {
            let result = try await worker.recognize(Result.self, command: command, image: content.image)
            let recognition = Recognition(image: frame.image, command: command, result: result,
                                          surfaceContent: frame.surfaceContent,
                                          recognizedArea: content.rectangle, capturedContent: content.rectangle)
            if result.map != nil || result.mini != nil || frame.generation != generation || !frame.isCurrent() {
                return recognition
            }
            cropped = recognition
        }
        // 整帧可以补回被元数据裁掉的 HUD。把识别结果及留边一起换算到实际窗口。
        let full = try await worker.recognize(Result.self, command: command, image: frame.image)
        if full.status == .mainHUDNotFound, let cropped { return cropped }
        return Recognition(image: frame.image, command: command, result: full,
                           surfaceContent: frame.surfaceContent,
                           recognizedArea: fullArea, capturedContent: content.rectangle)
    }

    private func reportMiniMap(_ status: MiniMapStatus, image: CGImage, age: Duration? = nil, markers: Int? = nil) {
        guard lastMiniMapStatus != status else { return }
        lastMiniMapStatus = status
        if let markers, markers > 0 {
            logger.notice("小地图已定位，绘制 \(markers) 个标记。")
        } else if let age {
            let milliseconds = age.components.seconds * 1_000 + age.components.attoseconds / 1_000_000_000_000_000
            logger.notice("小地图定位结果超龄，帧龄 \(milliseconds) ms。")
        } else {
            logger.notice("小地图\(status.rawValue, privacy: .public)，窗口帧 \(image.width) × \(image.height)。")
        }
    }
}
