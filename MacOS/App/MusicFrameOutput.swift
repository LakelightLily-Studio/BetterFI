import CoreMedia
import Foundation
import ScreenCaptureKit
import os

/// 采集回调直接唤醒演奏循环，最多缓存两帧以保留短暂亮灭的变化。
final class MusicFrameOutput: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
    struct Frame: Sendable {
        let samples: [MusicNoteDetector.Sample]
        let displayedAt: ContinuousClock.Instant
    }

    private struct State {
        var lastActivity = ContinuousClock.now
        var hasSample = false
        var finished = false
    }

    let frames: AsyncThrowingStream<Frame, any Error>
    private let continuation: AsyncThrowingStream<Frame, any Error>.Continuation
    private let state = OSAllocatedUnfairLock(initialState: State())

    override init() {
        (frames, continuation) = AsyncThrowingStream.makeStream(bufferingPolicy: .bufferingNewest(2))
        super.init()
    }

    var isFinished: Bool { state.withLock { $0.finished } }
    var isReceiving: Bool { state.withLock { ContinuousClock.now - $0.lastActivity < .seconds(1) } }

    /// 停止后即使流里还有已经缓存的帧，也不可再发送按键。
    func finish(throwing error: (any Error)? = nil) {
        let changed = state.withLock { state in
            guard !state.finished else { return false }
            state.finished = true
            return true
        }
        if changed { continuation.finish(throwing: error) }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let metadata = attachments.first, let rawStatus = metadata[.status] as? Int,
              let status = SCFrameStatus(rawValue: rawStatus) else { return }
        if status == .blank || status == .suspended || status == .stopped {
            finish(throwing: PlayCoverGame.failure("游戏画面不可用，已停止自动演奏。"))
            return
        }
        let now = ContinuousClock.now
        if status == .idle {
            state.withLock { if $0.hasSample { $0.lastActivity = now } }
            return
        }
        guard status == .complete || status == .started, let buffer = sampleBuffer.imageBuffer,
              let samples = MusicNoteDetector.sample(buffer) else { return }
        let displayedAt = (metadata[.displayTime] as? UInt64).flatMap { ticks in
            let age = (CMClockGetTime(CMClockGetHostTimeClock()) - CMClockMakeHostTimeFromSystemUnits(ticks)).seconds
            return ticks > 0 && age.isFinite && age >= 0 ? ContinuousClock.now - .seconds(age) : nil
        } ?? now
        let shouldYield = state.withLock { state in
            guard !state.finished else { return false }
            state.lastActivity = now
            state.hasSample = true
            return true
        }
        if shouldYield { continuation.yield(Frame(samples: samples, displayedAt: displayedAt)) }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        finish(throwing: error)
    }
}
