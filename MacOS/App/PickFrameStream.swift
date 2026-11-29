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
        let capturedAt: ContinuousClock.Instant
        let displayedAt: ContinuousClock.Instant
        let repeated: Bool
        let generation: UInt64
    }

    /// 按 ScreenCaptureKit 状态维护取帧有效期。短暂空白后，已失效的旧帧不能继续驱动输入。
    struct Activity: Sendable {
        private enum State { case awaitingFrame, live, idle, stopped }

        private var state = State.awaitingFrame
        private var lastActivity: ContinuousClock.Instant
        private(set) var generation: UInt64 = 0

        init(at now: ContinuousClock.Instant) { lastActivity = now }

        var isIdle: Bool { state == .idle }
        var isAcceptingInput: Bool { state != .stopped }

        mutating func receiveFrame(at now: ContinuousClock.Instant) -> Bool {
            guard state != .stopped else { return false }
            state = .live
            lastActivity = now
            return true
        }

        mutating func receiveIdle() {
            if state == .live { state = .idle }
        }

        mutating func interrupt(at now: ContinuousClock.Instant) {
            guard state == .live || state == .idle else { return }
            state = .awaitingFrame
            lastActivity = now
            generation &+= 1
        }

        mutating func stop() { state = .stopped }

        func isReceiving(at now: ContinuousClock.Instant) -> Bool {
            state != .stopped && (state == .idle || now - lastActivity < .seconds(1))
        }

        /// 用户仍在移动时，可等待同一条流自行恢复，但过期画面不能继续驱动输入。
        func shouldKeepRunning(at now: ContinuousClock.Instant, movementKeyIsHeld: @autoclosure () -> Bool) -> Bool {
            guard state != .stopped else { return false }
            if isReceiving(at: now) { return true }
            return movementKeyIsHeld() && now - lastActivity < .seconds(2)
        }

        func canUseFrame(generation: UInt64, at now: ContinuousClock.Instant) -> Bool {
            self.generation == generation && (state == .live || state == .idle) && isReceiving(at: now)
        }
    }

    /// 前台窗口变化或流停止时结束等待，并在任务退出前归还捕获资源。
    static func run(source: PlayCoverGame.WindowSource, isCurrent: @escaping @MainActor () -> Bool,
                    sourceIsCurrent: @escaping @MainActor () -> Bool = { true }, framesPerSecond: Int32 = 60, maximumSize: CGSize? = nil,
                    queueDepth: Int = 4, capturesFullWindow: Bool = false,
                    observe: (@MainActor (Frame, @escaping @MainActor () -> Bool) -> Void)? = nil,
                    consume: @MainActor (Frame, @escaping @MainActor () -> Bool) async throws -> Void) async throws {
        let output = Output(observeFrames: observe != nil)
        let configuration = SCStreamConfiguration()
        let scale = maximumSize.map { min(1, $0.width / source.width, $0.height / source.height) } ?? 1
        configuration.width = Int((source.width * scale).rounded())
        configuration.height = Int((source.height * scale).rounded())
        configuration.scalesToFit = true
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: framesPerSecond)
        configuration.queueDepth = max(1, queueDepth)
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
            while isCurrent(), sourceIsCurrent(), output.shouldKeepRunning({ PlayCoverGame.movementKeyIsHeld }) {
                output.repeatIdleFrame()
                do { try await Task.sleep(for: .milliseconds(100)) }
                catch { return }
            }
            output.finish()
        }
        // 即时观察者只取最新画面，不必等待拾取、传送等消费者处理上一帧。
        let observer: Task<Void, Never>?
        if let observe, let frames = output.observedFrames {
            observer = Task { @MainActor in
                for await frame in frames {
                    guard !Task.isCancelled, isCurrent() else { break }
                    let canObserve: @MainActor () -> Bool = { isCurrent() && output.canUseFrame(frame.generation) }
                    if canObserve() { observe(frame, canObserve) }
                }
            }
        } else {
            observer = nil
        }
        defer { observer?.cancel() }
        do {
            for await frame in output.frames {
                try Task.checkCancellation()
                guard isCurrent() else {
                    output.frameConsumed()
                    break
                }
                let generation = frame.generation
                let canConsume: @MainActor () -> Bool = { isCurrent() && output.canUseFrame(generation) }
                guard canConsume() else {
                    output.frameConsumed()
                    continue
                }
                defer { output.frameConsumed() }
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
            var activity = Activity(at: .now)
            var latest: Frame?
            /// 消费者尚未处理完上一帧时，不再把中间帧转换成 CGImage。
            var awaitingConsumption = false
        }

        let frames: AsyncStream<Frame>
        let observedFrames: AsyncStream<Frame>?
        private let continuation: AsyncStream<Frame>.Continuation
        private let observedContinuation: AsyncStream<Frame>.Continuation?
        private let state = OSAllocatedUnfairLock(initialState: State())

        init(observeFrames: Bool) {
            (frames, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
            if observeFrames {
                (observedFrames, observedContinuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
            } else {
                observedFrames = nil
                observedContinuation = nil
            }
            super.init()
        }

        func shouldKeepRunning(_ movementKeyIsHeld: () -> Bool) -> Bool {
            let activity = state.withLock { $0.activity }
            return activity.shouldKeepRunning(at: .now, movementKeyIsHeld: movementKeyIsHeld())
        }

        func canUseFrame(_ generation: UInt64) -> Bool {
            state.withLock { $0.activity.canUseFrame(generation: generation, at: .now) }
        }

        /// 主消费者完成一帧后允许转换下一帧；跳过的旧帧也必须归还这个标记。
        func frameConsumed() {
            state.withLock { $0.awaitingConsumption = false }
        }

        /// ScreenCaptureKit 确认画面静止时，延时和语音等待仍能在新一轮时钟检查后推进。
        func repeatIdleFrame() {
            state.withLock {
                guard $0.activity.isIdle, let frame = $0.latest, !$0.awaitingConsumption else { return }
                $0.awaitingConsumption = true
                yield(Frame(image: frame.image, windowImage: frame.windowImage, surfaceContent: frame.surfaceContent,
                            capturedAt: frame.capturedAt, displayedAt: .now, repeated: true, generation: frame.generation))
            }
        }

        func finish() {
            state.withLock {
                $0.activity.stop()
                $0.latest = nil
                $0.awaitingConsumption = false
            }
            continuation.finish()
            observedContinuation?.finish()
        }

        private func yield(_ frame: Frame) {
            continuation.yield(frame)
            observedContinuation?.yield(frame)
        }

        func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
            guard type == .screen,
                  let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                    as? [[SCStreamFrameInfo: Any]],
                  let metadata = attachments.first, let rawStatus = metadata[.status] as? Int,
                  let status = SCFrameStatus(rawValue: rawStatus) else { return }
            switch status {
            case .stopped:
                finish()
            case .blank, .suspended:
                state.withLock {
                    $0.activity.interrupt(at: .now)
                    $0.latest = nil
                    $0.awaitingConsumption = false
                }
            case .idle:
                state.withLock { $0.activity.receiveIdle() }
            case .complete, .started:
                guard let buffer = sample.imageBuffer else { return }
                let now = ContinuousClock.now
                let shouldConvert = state.withLock { state -> Bool in
                    guard state.activity.isAcceptingInput, !state.awaitingConsumption else { return false }
                    state.awaitingConsumption = true
                    return true
                }
                guard shouldConvert else { return }
                var converted: CGImage?
                guard VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &converted) == noErr,
                      let windowImage = converted else {
                    frameConsumed()
                    return
                }
                let bounds = CGRect(x: 0, y: 0, width: windowImage.width, height: windowImage.height)
                guard let pixels = Self.contentPixels(in: bounds, metadata: metadata) else {
                    frameConsumed()
                    return
                }
                let surfaceContent = pixels == bounds ? nil : pixels
                let image = surfaceContent.flatMap { windowImage.cropping(to: $0) } ?? windowImage
                let displayedAt = (metadata[.displayTime] as? UInt64).flatMap { time in
                    let hostNow = CMClockGetTime(CMClockGetHostTimeClock())
                    let age = (hostNow - CMClockMakeHostTimeFromSystemUnits(time)).seconds
                    return time > 0 && age.isFinite && age >= 0 ? now - .seconds(age) : nil
                } ?? now
                state.withLock {
                    guard $0.activity.receiveFrame(at: now) else {
                        $0.awaitingConsumption = false
                        return
                    }
                    let frame = Frame(image: image, windowImage: windowImage, surfaceContent: surfaceContent,
                                      capturedAt: now, displayedAt: displayedAt, repeated: false, generation: $0.activity.generation)
                    $0.latest = frame
                    yield(frame)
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
