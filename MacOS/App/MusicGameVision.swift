import CoreGraphics
import Foundation

/// 识别专辑菜单与结算按钮。实时音符仍由独立的采集流逐帧处理。
actor MusicGameVision {
    struct Screen: Decodable, Sendable {
        struct Bounds: Decodable, Sendable {
            let x: Double
            let y: Double
            let width: Double
            let height: Double

            var rectangle: CGRect { CGRect(x: x, y: y, width: width, height: height) }
        }

        let album: MapScreenPoint?
        let results: MapScreenPoint?
        let pause: Bounds?
        let playing: Bool
        let rewardsClaimed: Bool
        let canorus: [Bool]
    }

    private let worker = AutoStoryProcess(arguments: ["--music-stream", Bundle.main.resourceURL?
        .appending(path: "MusicGame").path ?? ""], feature: "自动千音雅集")
    private let colors = CGColorSpace(name: CGColorSpace.sRGB)!

    func inspect(_ image: CGImage) async throws -> Screen {
        try Task.checkCancellation()
        let scale = min(1, 1920 / Double(image.width), 1080 / Double(image.height))
        let width = Int((Double(image.width) * scale).rounded())
        let height = Int((Double(image.height) * scale).rounded())
        guard width >= 800, height >= 450 else {
            throw PlayCoverGame.failure("自动千音雅集需要至少 800 × 450 像素的游戏画面。")
        }
        let headerSize = 8
        var data = Data(count: headerSize + width * height * 4)
        let encoded = data.withUnsafeMutableBytes { buffer -> Bool in
            buffer.storeBytes(of: UInt32(width).littleEndian, toByteOffset: 0, as: UInt32.self)
            buffer.storeBytes(of: UInt32(height).littleEndian, toByteOffset: 4, as: UInt32.self)
            guard let context = CGContext(data: buffer.baseAddress?.advanced(by: headerSize), width: width,
                                          height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: colors, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue |
                                            CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard encoded else { throw PlayCoverGame.failure("无法编码千音雅集截图。") }
        return try await worker.request(Screen.self, payload: data)
    }

    func close() async { await worker.close() }

    /// 持续取帧可能含透明留边，先裁剪再分析结算界面。
    func inspectStreamFrame(_ image: CGImage) async throws -> Screen {
        try await inspect(MapCaptureContent.crop(image).image)
    }

    /// 在识别专辑图标后读取曲名，OCR 留在识别线程上。
    func albumTitle(in image: CGImage) throws -> String? { try MusicAlbumTitle.read(in: image) }
}
