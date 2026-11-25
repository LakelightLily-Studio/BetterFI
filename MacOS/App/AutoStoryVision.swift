import CoreGraphics
import Foundation
import Vision

/// 视觉辅助进程返回的图标位置，使用缩放帧左上角坐标。
struct AutoStoryBox: Decodable, Hashable, Sendable {
    let x: Int
    let y: Int
    let width: Int
    let height: Int
    let selected: Bool
    let orange: Bool
    var service: AutoStoryService?

    var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

/// 自动剧情在当前帧可用的界面信号。
struct AutoStoryObservation: Decodable, Sendable {
    let talk: Bool
    let black: Bool
    let interaction: Bool
    let map: Bool
    let main: Bool
    let goodsScreen: Bool
    let reward: Bool
    let closePage: Bool
    let characterPopup: Bool
    let triangle: AutoStoryBox?
    let exclamation: AutoStoryBox?
    let skip: AutoStoryBox?
    let confirm: AutoStoryBox?
    let collect: AutoStoryBox?
    let repeatExpedition: AutoStoryBox?
    let options: [AutoStoryBox]
    let hangout: [AutoStoryBox]
    let goods: [AutoStoryBox]

    private enum CodingKeys: String, CodingKey {
        case talk, black, interaction, map, main, goodsScreen, reward, closePage, characterPopup
        case triangle, exclamation, skip, confirm, collect, options, hangout, goods
        case repeatExpedition = "repeat"
    }
}

/// 将窗口内容缩放到原版识图尺寸，并在图标指示的选项区域运行 Vision。
actor AutoStoryVision {
    /// 同一套尺寸约束用于开流前的窗口和裁剪后的实际内容。
    struct UnsupportedFrameSize: LocalizedError {
        let width: Int
        let height: Int

        var errorDescription: String? {
            "自动剧情等待可识别画面（当前 \(width) × \(height) 像素，至少需要 800 × 450）。请还原或放大原神窗口。"
        }
    }

    nonisolated static func recognitionSize(width: Int, height: Int) throws -> CGSize {
        let scale = min(1, 1080 / Double(height), 1920 / Double(width))
        let size = CGSize(width: (Double(width) * scale).rounded(), height: (Double(height) * scale).rounded())
        guard size.width >= 800, size.height >= 450 else {
            throw UnsupportedFrameSize(width: width, height: height)
        }
        return size
    }

    struct Checks: OptionSet, Sendable {
        let rawValue: UInt8
        static let popups = Self(rawValue: 1)
        static let goods = Self(rawValue: 2)
        static let hangout = Self(rawValue: 4)
        static let daily = Self(rawValue: 8)
        static let expedition = Self(rawValue: 16)
        static let goodsConfirm = Self(rawValue: 32)
        static let expeditionRepeat = Self(rawValue: 64)
        static let goodsDeliver = Self(rawValue: 128)
    }

    struct Frame: Sendable {
        let observation: AutoStoryObservation
        let image: CGImage
        let size: CGSize
        let content: CGRect

        func point(_ box: AutoStoryBox) -> CGPoint {
            CGPoint(x: box.rect.midX / size.width, y: box.rect.midY / size.height)
        }
    }

    struct Option: Sendable {
        let box: AutoStoryBox
        let text: String
        let orange: Bool

        var service: AutoStoryService? { box.service ?? AutoStoryService.recognize(text, orange: orange) }
    }

    /// 同一选项的像素未变化时，延迟和语音等待期间可直接复用之前的 OCR。
    private struct TextCache {
        let pixels: Data?
        let text: String
    }

    private let process = AutoStoryProcess(arguments: ["--story-stream", Bundle.main.resourceURL?
        .appending(path: "AutoStory").path ?? ""])
    private var textCache: [AutoStoryBox: TextCache] = [:]
    private let colors = CGColorSpace(name: CGColorSpace.sRGB)!

    /// 在用户切回游戏前启动持久识别进程并加载首批模板。
    func warmUp() async {
        guard let context = CGContext(data: nil, width: 800, height: 450, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: colors, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue),
              let image = context.makeImage() else { return }
        _ = try? await recognize(image, checks: [], key: "F")
    }

    func recognize(_ source: CGImage, checks: Checks, key: String) async throws -> Frame? {
        try Task.checkCancellation()
        let cropped = MapCaptureContent.crop(source)
        let image = cropped.image
        let size = try Self.recognitionSize(width: image.width, height: image.height)
        let width = Int(size.width)
        let height = Int(size.height)
        let headerSize = 12
        var message = Data(count: headerSize + width * height * 4)
        let encoded = message.withUnsafeMutableBytes { buffer -> Bool in
            buffer.storeBytes(of: UInt32(width).littleEndian, toByteOffset: 0, as: UInt32.self)
            buffer.storeBytes(of: UInt32(height).littleEndian, toByteOffset: 4, as: UInt32.self)
            buffer[8] = checks.rawValue
            buffer[9] = key.utf8.first ?? 70
            guard let context = CGContext(data: buffer.baseAddress?.advanced(by: headerSize),
                                          width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: colors, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue |
                                            CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard encoded else { return nil }
        let reply = try await process.request(AutoStoryObservation.self, payload: message)
        if reply.options.isEmpty && reply.hangout.isEmpty { textCache.removeAll() }
        return Frame(observation: reply, image: image, size: size, content: cropped.rectangle)
    }

    /// 把变动的选项文字排在同一张小图上，只提交一次 OCR。
    func options(in frame: Frame, hangout: Bool) throws -> [Option] {
        let boxes = (hangout ? frame.observation.hangout : frame.observation.options)
            .sorted { ($0.y, $0.x) < ($1.y, $1.x) }
        let bounds = CGRect(origin: .zero, size: frame.size)
        let transform = CGAffineTransform(scaleX: Double(frame.image.width) / bounds.width,
                                          y: Double(frame.image.height) / bounds.height)
        var updated: [AutoStoryBox: TextCache] = [:]
        var pending: [(box: AutoStoryBox, crop: CGImage, pixels: Data?)] = []
        defer { textCache = updated }
        for box in boxes {
            try Task.checkCancellation()
            let area: CGRect
            if hangout {
                let left = box.rect.midX < bounds.midX
                let start = left ? bounds.width * 0.02 : box.rect.maxX
                let end = left ? box.rect.minX : bounds.width * 0.98
                // 原版要求选项外侧有足够的文字空间，排除靠边的误匹配。
                guard end - start >= bounds.width / 8 else { continue }
                area = CGRect(x: start, y: box.rect.minY - box.rect.height * 0.67,
                              width: max(0, end - start), height: box.rect.height * 2.34)
            } else {
                area = box.rect
            }
            let pixelsRect = area.intersection(bounds).applying(transform).integral
            guard !pixelsRect.isEmpty, let crop = frame.image.cropping(to: pixelsRect),
                  crop.width > 8, crop.height > 8 else { continue }
            let pixels = fingerprint(crop)
            if let pixels, let previous = textCache[box], previous.pixels == pixels {
                updated[box] = previous
            } else {
                pending.append((box, crop, pixels))
            }
        }
        let text = try readLines(pending.map(\.crop))
        for (item, text) in zip(pending, text) {
            updated[item.box] = TextCache(pixels: item.pixels, text: text)
        }
        return boxes.compactMap { box in
            if hangout, updated[box] == nil { return nil }
            return Option(box: box, text: updated[box]?.text ?? "", orange: box.orange)
        }
    }

    private func readLines(_ crops: [CGImage]) throws -> [String] {
        guard !crops.isEmpty else { return [] }
        var rows: [CGRect] = []
        var y = 12
        for crop in crops {
            let width = min(960, crop.width)
            let height = max(1, crop.height * width / crop.width)
            rows.append(CGRect(x: 0, y: y, width: width, height: height))
            y += height + 16
        }
        let width = Int(rows.map(\.width).max() ?? 0)
        guard let context = CGContext(data: nil, width: width, height: y, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: colors, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue) else {
            return Array(repeating: "", count: crops.count)
        }
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: y))
        for (image, row) in zip(crops, rows) {
            context.draw(image, in: CGRect(x: row.minX, y: CGFloat(y) - row.maxY, width: row.width, height: row.height))
        }
        guard let sheet = context.makeImage() else { return Array(repeating: "", count: crops.count) }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        // 与应用已预热的拾取 Vision 语言模型共用配置。
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = true
        try VNImageRequestHandler(cgImage: sheet, orientation: .up).perform([request])
        let observations = (request.results ?? []).sorted { $0.boundingBox.midY > $1.boundingBox.midY }
        return rows.map { row in
            observations.filter { row.minY <= (1 - $0.boundingBox.midY) * CGFloat(y)
                && (1 - $0.boundingBox.midY) * CGFloat(y) <= row.maxY }
                .compactMap { $0.topCandidates(1).first?.string }.joined()
        }
    }

    func close() async {
        textCache.removeAll()
        await process.close()
    }

    private func fingerprint(_ crop: CGImage) -> Data? {
        let width = min(360, crop.width)
        let height = min(36, crop.height)
        var result = Data(count: width * height)
        let success = result.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return success ? result : nil
    }
}
