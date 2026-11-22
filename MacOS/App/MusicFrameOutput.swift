import CoreMedia
import Foundation
import ScreenCaptureKit
import os

/// 采集线程只保留最新一帧的六个采样值，避免积压的旧音符进入按键循环。
final class MusicFrameOutput: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
    /// 已采样的新帧或停止原因。
    enum Update: Sendable {
        case frame([UInt8], ContinuousClock.Instant)
        case stopped(String)
    }

    private let update = OSAllocatedUnfairLock<Update?>(initialState: nil)

    func takeLatest() -> Update? {
        update.withLock { slot in
            let latest = slot
            if case .frame = slot { slot = nil }
            return latest
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let rawStatus = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: rawStatus) else { return }
        if status == .blank || status == .suspended || status == .stopped {
            stop("游戏画面不可用，已停止自动演奏。")
            return
        }
        guard status == .complete || status == .started, let buffer = sampleBuffer.imageBuffer,
              let blue = MusicNoteDetector.sample(buffer) else { return }
        update.withLock { slot in
            if case .stopped = slot { return }
            slot = .frame(blue, .now)
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        stop(error.localizedDescription)
    }

    private func stop(_ reason: String) {
        update.withLock { $0 = .stopped(reason) }
    }
}
