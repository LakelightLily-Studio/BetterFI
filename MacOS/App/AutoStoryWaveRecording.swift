import Foundation

/// 将主动开启的 Silero 诊断录音保存为 16 kHz 单声道 WAV。
final class AutoStoryWaveRecording {
    let url: URL
    private let file: FileHandle
    private var bytes: UInt32 = 0

    init() throws {
        let directory = BetterFIPaths.applicationSupport.appending(path: "AutoStory/VoiceDiagnostics")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appending(path: "Silero-\(UUID().uuidString).wav")
        guard FileManager.default.createFile(atPath: url.path, contents: Data(count: 44)) else {
            throw PlayCoverGame.failure("无法创建语音诊断录音。")
        }
        file = try FileHandle(forWritingTo: url)
        try file.seek(toOffset: 44)
    }

    func append(_ samples: [Float]) throws {
        let pcm = samples.map { Int16(($0 * 32767).rounded()).littleEndian }
        let data = pcm.withUnsafeBytes { Data($0) }
        guard UInt64(bytes) + UInt64(data.count) <= UInt64(UInt32.max) - 36 else {
            throw PlayCoverGame.failure("录音已达到 WAV 文件容量。")
        }
        try file.write(contentsOf: data)
        bytes += UInt32(data.count)
    }

    func finish() throws {
        var header = Data("RIFF".utf8)
        func add<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { header.append(contentsOf: $0) }
        }
        add(36 + bytes)
        header.append(Data("WAVEfmt ".utf8))
        add(UInt32(16))
        add(UInt16(1))
        add(UInt16(1))
        add(UInt32(16_000))
        add(UInt32(32_000))
        add(UInt16(2))
        add(UInt16(16))
        header.append(Data("data".utf8))
        add(bytes)
        defer { try? file.close() }
        try file.seek(toOffset: 0)
        try file.write(contentsOf: header)
    }
}
