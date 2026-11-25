import CoreMedia
import Foundation
@preconcurrency import ScreenCaptureKit
import os

/// 将进程音频交给诊断和 Silero，识别来不及时只保留最近的缓冲。
final class AutoStoryAudioOutput: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
    let samples: AsyncThrowingStream<[Float], any Error>
    private let output: AsyncThrowingStream<[Float], any Error>.Continuation
    let queue = DispatchQueue(label: "BetterFI.AutoStory.Audio", qos: .userInitiated)
    private let converter = OSAllocatedUnfairLock(initialState: AutoStoryPCM())

    override init() {
        (samples, output) = AsyncThrowingStream.makeStream(bufferingPolicy: .bufferingNewest(12))
        super.init()
    }

    func receive(_ buffers: UnsafePointer<AudioBufferList>, format: AutoStoryPCM.Format) {
        let converted = converter.withLockUnchecked { $0.convert(buffers, format: format) }
        if !converted.isEmpty { output.yield(converted) }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) { output.finish(throwing: error) }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, let description = sample.formatDescription.flatMap({
            CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee
        }), let format = AutoStoryPCM.Format(description) else { return }
        _ = try? sample.withAudioBufferList { buffers, _ in
            receive(UnsafePointer(buffers.unsafeMutablePointer), format: format)
        }
    }
}
