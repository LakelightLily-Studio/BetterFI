import AudioToolbox
import CoreMedia
import Foundation
@preconcurrency import ScreenCaptureKit

/// ScreenCaptureKit 的游戏音频回调，仅保留最近的单声道 PCM 帧。
final class AutoStoryAudioOutput: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
    let samples: AsyncStream<[Float]>
    private let output: AsyncStream<[Float]>.Continuation
    let queue = DispatchQueue(label: "BetterFI.AutoStory.Audio", qos: .userInitiated)

    override init() {
        (samples, output) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(12))
        super.init()
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) { output.finish() }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, let format = sample.formatDescription,
              let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              description.mFormatID == kAudioFormatLinearPCM, description.mSampleRate == 16_000,
              description.mChannelsPerFrame == 1 else { return }
        _ = try? sample.withAudioBufferList { buffers, _ in
            guard let first = buffers.first, let bytes = first.mData, first.mDataByteSize > 0 else { return }
            if description.mFormatFlags & kAudioFormatFlagIsFloat != 0, description.mBitsPerChannel == 32 {
                let pcm = UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: Float.self), count: Int(first.mDataByteSize) / 4)
                output.yield(pcm.map { $0.isFinite ? min(1, max(-1, $0)) : 0 })
            } else if description.mBitsPerChannel == 16, description.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0 {
                let pcm = UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: Int16.self), count: Int(first.mDataByteSize) / 2)
                output.yield(pcm.map { Float($0) / 32768 })
            }
        }
    }
}
