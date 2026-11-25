import AudioToolbox

/// 将游戏 PCM 的交错或分离声道混成 16 kHz，跨回调保留未凑满的采样区间。
struct AutoStoryPCM: Sendable {
    struct Format: Sendable {
        let rate: Double
        let channels: Int
        let sampleBytes: Int
        let isFloat: Bool
        let isPlanar: Bool

        init?(_ description: AudioStreamBasicDescription) {
            let flags = description.mFormatFlags
            let floating = flags & kAudioFormatFlagIsFloat != 0
            let signed = flags & kAudioFormatFlagIsSignedInteger != 0
            let planar = flags & kAudioFormatFlagIsNonInterleaved != 0
            let bytes = Int(description.mBitsPerChannel / 8)
            let channels = Int(description.mChannelsPerFrame)
            guard description.mFormatID == kAudioFormatLinearPCM,
                  flags & kAudioFormatFlagIsBigEndian == 0,
                  (floating && description.mBitsPerChannel == 32) || (signed && description.mBitsPerChannel == 16),
                  (8_000...192_000).contains(description.mSampleRate), (1...32).contains(channels),
                  Int(description.mBytesPerFrame) == bytes * (planar ? 1 : channels) else { return nil }
            rate = description.mSampleRate
            self.channels = channels
            sampleBytes = bytes
            isFloat = floating
            isPlanar = planar
        }
    }

    private var rate = 0.0
    private var remaining = 0.0
    private var total = 0.0

    mutating func convert(_ buffers: UnsafePointer<AudioBufferList>, format: Format) -> [Float] {
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffers))
        let usedBuffers = format.isPlanar ? format.channels : 1
        guard list.count >= usedBuffers else { return [] }
        let channelsPerBuffer = format.isPlanar ? 1 : format.channels
        let bytesPerFrame = format.sampleBytes * channelsPerBuffer
        let planes = list.prefix(usedBuffers).compactMap { buffer -> UnsafeRawBufferPointer? in
            guard let address = buffer.mData, buffer.mDataByteSize > 0 else { return nil }
            return UnsafeRawBufferPointer(start: address, count: Int(buffer.mDataByteSize))
        }
        guard planes.count == usedBuffers,
              let frames = planes.map({ $0.count / bytesPerFrame }).min(), frames > 0 else { return [] }
        let width = format.rate / 16_000
        if rate != format.rate {
            rate = format.rate
            remaining = width
            total = 0
        }
        var output: [Float] = []
        output.reserveCapacity(Int(Double(frames) / width) + 1)
        for frame in 0..<frames {
            var mixed: Float = 0
            for plane in planes {
                for channel in 0..<channelsPerBuffer {
                    let offset = frame * bytesPerFrame + channel * format.sampleBytes
                    let sample = format.isFloat ? plane.loadUnaligned(fromByteOffset: offset, as: Float.self)
                        : Float(plane.loadUnaligned(fromByteOffset: offset, as: Int16.self)) / 32768
                    if sample.isFinite { mixed += min(1, max(-1, sample)) }
                }
            }
            let sample = Double(mixed) / Double(format.channels)
            // 按各输入采样与 16 kHz 输出区间的重叠长度求均值，避免丢弃回调末尾。
            var pending = 1.0
            while pending > 0.000_000_1 {
                let overlap = min(pending, remaining)
                total += sample * overlap
                pending -= overlap
                remaining -= overlap
                if remaining <= 0.000_000_1 {
                    output.append(Float(total / width))
                    remaining = width
                    total = 0
                }
            }
        }
        return output
    }
}
