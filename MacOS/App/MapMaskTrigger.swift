import AppKit
import os

/// 独立识别任务只保留最新帧，地图求解不会阻塞拾取、剧情或快速传送。
@MainActor
final class MapMaskTrigger {
    private struct Result: Decodable, Sendable {
        let map: MapScreenBounds?
        let mini: MapPlayerPosition?
    }

    private struct Frame {
        let image: CGImage
        let displayedAt: ContinuousClock.Instant
        let app: NSRunningApplication
        let windowID: CGWindowID
        let isCurrent: @MainActor () -> Bool
    }

    private struct Recognition {
        let image: CGImage
        let command: MapRecognitionWorker.Command
        let result: Result
        let area: CGRect
        let contentSize: CGSize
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
        pending = Frame(image: image, displayedAt: displayedAt, app: app, windowID: windowID, isCurrent: isCurrent)
        startIfNeeded()
    }

    func reset() {
        pending = nil
        task?.cancel()
        overlay.hide()
        lastRecognition = nil
        nextSampleAt = .now
    }

    func close() async {
        reset()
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
        guard frame.isCurrent(), ContinuousClock.now - frame.displayedAt < .milliseconds(650) else { return }
        let command: MapRecognitionWorker.Command = model.miniMapEnabled ? .mapMaskWithMiniMap : .mapMask
        let recognition: Recognition
        if let cached = lastRecognition, cached.image === frame.image, cached.command == command {
            recognition = cached
        } else {
            let content = MapCaptureContent.crop(frame.image)
            let result = try await worker.recognize(Result.self, command: command, image: content.image)
            recognition = Recognition(image: frame.image, command: command, result: result, area: content.rectangle,
                                      contentSize: CGSize(width: content.image.width, height: content.image.height))
        }
        try Task.checkCancellation()
        guard frame.isCurrent(), !model.points.isEmpty,
              let window = PlayCoverGame.windowBounds(frame.windowID, processID: frame.app.processIdentifier) else {
            overlay.hide()
            return
        }
        // 特征首次加载可能超时。保留识别结果，供取帧器确认仍是同一张静止画面时复用。
        lastRecognition = recognition
        guard ContinuousClock.now - frame.displayedAt < .milliseconds(800) else { overlay.hide(); return }
        if let map = recognition.result.map {
            overlay.render(viewport: map, area: recognition.area, isMiniMap: false,
                           app: frame.app, windowID: frame.windowID, windowBounds: window)
        } else if model.miniMapEnabled, let mini = recognition.result.mini {
            let (viewport, region) = MapMaskProjection.miniViewport(centerX: mini.x, centerY: mini.y,
                                                                   imageSize: recognition.contentSize)
            let clip = recognition.area
            let area = CGRect(x: clip.minX + region.minX * clip.width, y: clip.minY + region.minY * clip.height,
                              width: region.width * clip.width, height: region.height * clip.height)
            overlay.render(viewport: viewport, area: area, isMiniMap: true,
                           app: frame.app, windowID: frame.windowID, windowBounds: window)
        } else {
            overlay.hide()
        }
    }
}
