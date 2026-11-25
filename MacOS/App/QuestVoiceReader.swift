import CoreGraphics
import Foundation
import Vision

/// 从原版场景配置的底部字幕区提取角色名与正文。OCR 在截图和 UI 线程之外运行。
actor QuestVoiceReader {
    struct Line: Sendable {
        let speaker: String
        let text: String
        var identity: String { QuestVoiceConfiguration.normalize(text) }
    }

    private struct Scene: Decodable {
        struct Area: Decodable {
            let left: Double, top: Double, right: Double, bottom: Double
            enum CodingKeys: String, CodingKey { case left = "Left", top = "Top", right = "Right", bottom = "Bottom" }
        }
        let width: Double, height: Double
        let nameArea: Area, textArea: Area
        enum CodingKeys: String, CodingKey {
            case width = "Width", height = "Height", nameArea = "NameArea", textArea = "TextArea"
        }
    }

    private let scene: Scene? = {
        guard let url = Bundle.main.resourceURL?.appending(path: "AutoStory/auto-scene.json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Scene.self, from: data)
    }()

    func read(_ image: CGImage) throws -> Line? {
        try Task.checkCancellation()
        guard let scene else { throw QuestVoiceError("缺少自动配音场景配置。") }
        let w = Double(image.width), h = Double(image.height)
        let sx = w / scene.width, sy = h / scene.height
        // 对 16:10 窗口保留少量纵向余量。名字的金色掩码排除白色对白与选项。
        let name = scene.nameArea
        let nameRect = CGRect(x: name.left * sx, y: (name.top - 35) * sy,
                              width: (name.right - name.left) * sx, height: (name.bottom - name.top + 60) * sy)
        guard let nameCrop = image.cropping(to: nameRect.integral), let gold = goldText(nameCrop),
              let nameMatch = try recognize(gold).filter({ abs($0.midX - 0.5) < 0.25 && $0.text.count <= 22 })
                .min(by: { abs($0.midX - 0.5) < abs($1.midX - 0.5) }) else { return nil }
        try Task.checkCancellation()
        let text = scene.textArea
        let nameBottom = nameRect.maxY - nameMatch.lowerY * nameRect.height
        let top = max((text.top - 75) * sy, nameBottom + 13 * sy)
        let rect = CGRect(x: text.left * sx, y: top, width: (text.right - text.left) * sx,
                          height: min(text.bottom * sy - top, 162 * sy))
        guard rect.height > 0, let crop = image.cropping(to: rect.integral) else { return nil }
        let rows = try recognize(crop).filter { $0.width >= 0.03 && abs($0.midX - 0.5) < 0.22 }
            .sorted { $0.lowerY > $1.lowerY }
        let joined = rows.prefix(3).map(\.text).joined()
        guard QuestVoiceConfiguration.normalize(joined).count >= 2 else { return nil }
        return Line(speaker: nameMatch.text, text: joined)
    }

    private func recognize(_ image: CGImage) throws -> [(text: String, midX: CGFloat, lowerY: CGFloat, width: CGFloat)] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US", "ja-JP"]
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { observation -> (text: String, midX: CGFloat, lowerY: CGFloat, width: CGFloat)? in
            guard let result = observation.topCandidates(1).first, result.confidence >= 0.3 else { return nil }
            let box = observation.boundingBox
            return (result.string, box.midX, box.minY, box.width)
        }
    }

    private func goldText(_ image: CGImage) -> CGImage? {
        let w = image.width, h = image.height
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var count = 0
        for i in stride(from: 0, to: w * h * 4, by: 4) {
            let red = Int(bytes[i]), green = Int(bytes[i + 1]), blue = Int(bytes[i + 2])
            let matches = red >= 175 && green >= 120 && blue <= 160 && red - green >= 10
                && green - blue >= 35 && red - blue >= 75
            let shade: UInt8 = matches ? 255 : 0
            bytes[i] = shade
            bytes[i + 1] = shade
            bytes[i + 2] = shade
            if matches { count += 1 }
        }
        return count >= max(12, w * h / 650) ? context.makeImage() : nil
    }
}
