import AppKit
import os

/// 独立识别任务只保留最新帧，地图求解不会阻塞拾取、剧情或快速传送。
@MainActor
final class MapMaskTrigger {
    private struct Result: Decodable, Sendable {
        let map: MapScreenBounds?
        let mini: MapMaskProjection.MiniViewport?
    }

    private struct Frame {
        let image: CGImage
        let displayedAt: ContinuousClock.Instant
        let app: NSRunningApplication
        let windowID: CGWindowID
        let generation: UInt64
        let isCurrent: @MainActor () -> Bool
    }

    private struct Recognition {
        let image: CGImage
        let command: MapRecognitionWorker.Command
        let result: Result
        let area: CGRect
    }

    private enum MiniMapStatus {
        case unrecognized, noPoints, visible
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
    private var generation: UInt64 = 0

    init(model: MapMaskModel, overlay: MapMaskOverlay) {
        self.model = model
        self.overlay = overlay
    }

    func submit(_ image: CGImage, at displayedAt: ContinuousClock.Instant, app: NSRunningApplication,
                windowID: CGWindowID, isCurrent: @escaping @MainActor () -> Bool) {
        guard !model.points.isEmpty else {
            reset()
            return
        }
        let now = ContinuousClock.now
        guard now >= nextSampleAt, now - displayedAt < .milliseconds(650) else { return }
        nextSampleAt = now + .milliseconds(180)
        pending = Frame(image: image, displayedAt: displayedAt, app: app, windowID: windowID,
                        generation: generation, isCurrent: isCurrent)
        startIfNeeded()
    }

    func reset() {
        // 切换捕获流时使旧帧失效，仍让子进程完成首次特征加载。
        generation &+= 1
        pending = nil
        overlay.hide()
        lastRecognition = nil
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
                    try await process(frame)
                    lastError = nil
                } catch {
                    guard !Task.isCancelled else { break }
                    guard frame.generation == generation else { continue }
                    overlay.hide()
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

    private func process(_ frame: Frame) async throws {
        guard frame.generation == generation, frame.isCurrent(),
              ContinuousClock.now - frame.displayedAt < .milliseconds(650) else { return }
        let command: MapRecognitionWorker.Command = model.miniMapEnabled ? .mapMaskWithMiniMap : .mapMask
        let recognition: Recognition
        if let cached = lastRecognition, cached.image === frame.image, cached.command == command {
            recognition = cached
        } else {
            recognition = try await recognize(frame, command: command)
        }
        try Task.checkCancellation()
        guard frame.generation == generation else { return }
        guard frame.isCurrent(), !model.points.isEmpty,
              let window = PlayCoverGame.windowBounds(frame.windowID, processID: frame.app.processIdentifier) else {
            overlay.hide()
            return
        }
        // 特征首次加载可能超时。保留识别结果，供取帧器确认仍是同一张静止画面时复用。
        lastRecognition = recognition
        guard ContinuousClock.now - frame.displayedAt < .milliseconds(800) else { overlay.hide(); return }
        if let map = recognition.result.map {
            overlay.render(area: recognition.area, isMiniMap: false,
                           app: frame.app, windowID: frame.windowID, windowBounds: window, project: map.project)
        } else if model.miniMapEnabled, let mini = recognition.result.mini {
            let count = overlay.render(area: mini.area.inContent(recognition.area), isMiniMap: true,
                                       app: frame.app, windowID: frame.windowID, windowBounds: window, project: mini.project)
            reportMiniMap(count, image: frame.image)
        } else {
            overlay.hide()
            if model.miniMapEnabled { reportMiniMap(nil, image: frame.image) }
        }
    }

    private func recognize(_ frame: Frame, command: MapRecognitionWorker.Command) async throws -> Recognition {
        // 完整窗口保留左上角 HUD 和窗口坐标。只有整帧未识别时才尝试去掉透明留边。
        let full = try await worker.recognize(Result.self, command: command, image: frame.image)
        if full.map == nil, full.mini == nil, frame.generation == generation, frame.isCurrent() {
            let content = MapCaptureContent.crop(frame.image)
            if content.image !== frame.image {
                let cropped = try await worker.recognize(Result.self, command: command, image: content.image)
                return Recognition(image: frame.image, command: command, result: cropped, area: content.rectangle)
            }
        }
        return Recognition(image: frame.image, command: command, result: full,
                           area: CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    private func reportMiniMap(_ markers: Int?, image: CGImage) {
        let status: MiniMapStatus
        if let markers {
            status = markers == 0 ? .noPoints : .visible
        } else {
            status = .unrecognized
        }
        guard lastMiniMapStatus != status else { return }
        lastMiniMapStatus = status
        if let markers {
            logger.notice("小地图已定位，绘制 \(markers) 个标记。")
        } else {
            logger.notice("当前帧未定位到小地图，窗口帧 \(image.width) × \(image.height)。")
        }
    }
}
