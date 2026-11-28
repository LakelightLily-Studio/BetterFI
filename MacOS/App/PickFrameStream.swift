import CoreMedia
@preconcurrency import ScreenCaptureKit
import VideoToolbox
import os

/// 持续捕获原神窗口，识别未完成时只保留最新的待处理帧。
@MainActor
enum PickFrameStream {
    private nonisolated static let logger = Logger(subsystem: "io.bettergi.mac.prototype", category: "PickCapture")

    struct Unavailable: Error {}

    struct Frame: Sendable {
        let image: CGImage
        let windowImage: CGImage
        let surfaceContent: CGRect?
        let displayedAt: ContinuousClock.Instant
        let repeated: Bool
    }

    /// 前台窗口变化或流停止时结束等待，并在任务退出前归还捕获资源。
    static func run(source: PlayCoverGame.WindowSource, isCurrent: @escaping @MainActor () -> Bool,
                    sourceIsCurrent: @escaping @MainActor () -> Bool = { true }, framesPerSecond: Int32 = 60, maximumSize: CGSize? = nil,
                    capturesFullWindow: Bool = false,
                    repeatIdleFrames: @escaping @MainActor () -> Bool = { false },
                    consume: @MainActor (Frame, @MainActor () -> Bool) async throws -> Void) async throws {
        let output = Output()
        let configuration = SCStreamConfiguration()
        let scale = maximumSize.map { min(1, $0.width / source.width, $0.height / source.height) } ?? 1
        configuration.width = Int((source.width * scale).rounded())
        configuration.height = Int((source.height * scale).rounded())
        configuration.scalesToFit = true
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: framesPerSecond)
        configuration.queueDepth = 4
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        configuration.ignoreGlobalClipSingleWindow = capturesFullWindow
        let stream = SCStream(filter: source.filter, configuration: configuration, delegate: output)
        do {
            try stream.addStreamOutput(output, type: .screen,
                                       sampleHandlerQueue: DispatchQueue(label: "BetterFI.PickCapture", qos: .userInitiated))
            try await setCapture(stream, running: true)
            logger.notice("实时触发持续取帧已启动，窗口 \(source.windowID)，缓冲尺寸 \(configuration.width) × \(configuration.height)。")
        } catch {
            output.finish()
            try Task.checkCancellation()
            logger.error("持续取帧启动失败：\(error.localizedDescription, privacy: .public)")
            throw Unavailable()
        }

        // 静止画面只会收到 idle。监视流状态和焦点，画面到达时直接唤醒识别。
        let monitor = Task { @MainActor in
            while isCurrent() && sourceIsCurrent() && output.isReceiving {
                if repeatIdleFrames() { output.repeatIdleFrame() }
                do { try await Task.sleep(for: .milliseconds(100)) }
                catch { return }
            }
            output.finish()
        }
        let canConsume: @MainActor () -> Bool = { isCurrent() && output.isReceiving }
        do {
            for await frame in output.frames {
                try Task.checkCancellation()
                guard canConsume() else { break }
                try await consume(frame, canConsume)
            }
        } catch {
            monitor.cancel()
            output.finish()
            try? await setCapture(stream, running: false)
            throw error
        }
        monitor.cancel()
        output.finish()
        try? await setCapture(stream, running: false)
        try Task.checkCancellation()
        if isCurrent(), sourceIsCurrent() {
            logger.notice("持续取帧中断，暂时回退到单次截图。")
            throw Unavailable()
        }
    }

    /// 在主 actor 上发起 ScreenCaptureKit 调用，只跨线程传递完成结果。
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

    /// 托管样本和最新帧缓冲；停止后拒绝使用已经在途的识别结果。
    private final class Output: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
        private struct State {
            var lastActivity = ContinuousClock.now
            var latest: Frame?
            var idle = false
            var finished = false
        }

        let frames: AsyncStream<Frame>
        private let continuation: AsyncStream<Frame>.Continuation
        private let state = OSAllocatedUnfairLock(initialState: State())

        override init() {
            (frames, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
            super.init()
        }

        var isReceiving: Bool {
            state.withLock { !$0.finished && ContinuousClock.now - $0.lastActivity < .seconds(1) }
        }

        /// ScreenCaptureKit 确认画面静止时，延时和语音等待仍能在新一轮时钟检查后推进。
        func repeatIdleFrame() {
            state.withLock {
                guard $0.idle, !$0.finished, let frame = $0.latest else { return }
                continuation.yield(Frame(image: frame.image, windowImage: frame.windowImage, surfaceContent: frame.surfaceContent,
                                         displayedAt: .now, repeated: true))
            }
        }

        func finish() {
            state.withLock { $0.finished = true }
            continuation.finish()
        }

        func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
            guard type == .screen,
                  let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                    as? [[SCStreamFrameInfo: Any]],
                  let metadata = attachments.first, let rawStatus = metadata[.status] as? Int,
                  let status = SCFrameStatus(rawValue: rawStatus) else { return }
            switch status {
            case .blank, .suspended, .stopped:
                finish()
            case .idle:
                state.withLock {
                    if $0.latest != nil {
                        $0.lastActivity = .now
                        $0.idle = true
                    }
                }
            case .complete, .started:
                guard let buffer = sample.imageBuffer else { return }
                let now = ContinuousClock.now
                var converted: CGImage?
                guard VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &converted) == noErr,
                      let windowImage = converted else { return }
                let bounds = CGRect(x: 0, y: 0, width: windowImage.width, height: windowImage.height)
                guard let pixels = Self.contentPixels(in: bounds, metadata: metadata) else { return }
                let surfaceContent = pixels == bounds ? nil : pixels
                let image = surfaceContent.flatMap { windowImage.cropping(to: $0) } ?? windowImage
                let displayedAt = (metadata[.displayTime] as? UInt64).flatMap { time in
                    let hostNow = CMClockGetTime(CMClockGetHostTimeClock())
                    let age = (hostNow - CMClockMakeHostTimeFromSystemUnits(time)).seconds
                    return time > 0 && age.isFinite && age >= 0 ? now - .seconds(age) : nil
                } ?? now
                let frame = Frame(image: image, windowImage: windowImage, surfaceContent: surfaceContent,
                                  displayedAt: displayedAt, repeated: false)
                state.withLock {
                    $0.latest = frame
                    $0.idle = false
                    $0.lastActivity = now
                    continuation.yield(frame)
                }
            @unknown default:
                break
            }
        }

        func stream(_ stream: SCStream, didStopWithError error: any Error) {
            logger.error("持续取帧已停止：\(error.localizedDescription, privacy: .public)")
            finish()
        }

        /// 窗口缩放后按有效内容裁剪，避免缓冲区留边干扰拾取坐标。
        private static func contentPixels(in bounds: CGRect, metadata: [SCStreamFrameInfo: Any]) -> CGRect? {
            guard let dictionary = metadata[.contentRect] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dictionary as CFDictionary),
                  let scale = metadata[.scaleFactor] as? CGFloat, scale > 0 else { return bounds }
            let pixels = rect.applying(CGAffineTransform(scaleX: scale, y: scale)).integral.intersection(bounds)
            return pixels.isEmpty ? nil : pixels
        }
    }
}
