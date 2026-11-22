import CoreGraphics
import Foundation
import Vision

/// 识别结果同时保留文本和置信度，便于界面判断识别质量。
struct ItemNameResult: Sendable {
    let text: String
    let confidence: Float
}

/// 使用 macOS 原生 Vision 识别 F 提示右侧的物品名称。
actor ItemNameRecognizer {
    func recognize(in image: CGImage, prompt: PickPrompt) async throws -> ItemNameResult {
        try Task.checkCancellation()
        guard image.width > 0, image.height > 0 else { return ItemNameResult(text: "", confidence: 0) }
        let imageBounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let textBounds = CGRect(x: prompt.textX, y: prompt.textY,
                                width: prompt.textWidth, height: prompt.textHeight)
            .intersection(imageBounds)
        guard textBounds.width > 2, textBounds.height > 2 else {
            return ItemNameResult(text: "", confidence: 0)
        }

        // Vision 的归一化区域以左下角为原点，截图坐标以左上角为原点。
        let region = CGRect(x: textBounds.minX / CGFloat(image.width),
                            y: 1 - textBounds.maxY / CGFloat(image.height),
                            width: textBounds.width / CGFloat(image.width),
                            height: textBounds.height / CGFloat(image.height))
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = true
        request.regionOfInterest = region
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        try handler.perform([request])
        try Task.checkCancellation()

        let candidates = (request.results ?? [])
            .compactMap { observation -> (text: String, confidence: Float, box: CGRect)? in
                guard let candidate = observation.topCandidates(1).first else { return nil }
                return (candidate.string, candidate.confidence, observation.boundingBox)
            }
            .sorted { lhs, rhs in
                if abs(lhs.box.midY - rhs.box.midY) > 0.02 { return lhs.box.midY > rhs.box.midY }
                return lhs.box.minX < rhs.box.minX
            }
        let text = candidates.map(\.text).joined()
        let confidence = candidates.map(\.confidence).max() ?? 0
        return ItemNameResult(text: text, confidence: confidence)
    }
}
