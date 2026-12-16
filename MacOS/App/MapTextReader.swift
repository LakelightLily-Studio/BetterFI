import CoreGraphics
import Foundation
import Vision

/// 识别地图区域列表及传送面板文字，返回相对截图的位置。
actor MapTextReader {
    /// 匹配到的词及其边框，使用整张有效截图左上角为原点的归一化坐标。
    struct Label: Sendable {
        let name: String
        let bounds: CGRect
        let exact: Bool
        let confidence: Float

        var location: CGPoint { CGPoint(x: bounds.midX, y: bounds.midY) }
    }

    enum LabelMatch {
        case word, substring
    }

    /// 裁出当前寻找的控件范围，匹配到词时按词框换回原图坐标。
    func labels(_ names: [String], in image: CGImage, region: CGRect, match: LabelMatch = .substring) throws -> [Label] {
        try Task.checkCancellation()
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let pixels = region.applying(.init(scaleX: width, y: height)).integral
            .intersection(CGRect(x: 0, y: 0, width: width, height: height))
        let words = names.map { (name: $0, normalized: Self.normalize($0)) }
            .filter { !$0.normalized.isEmpty }.sorted { $0.normalized.count > $1.normalized.count }
        guard !words.isEmpty, !pixels.isEmpty, let crop = image.cropping(to: pixels) else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        try VNImageRequestHandler(cgImage: crop, orientation: .up).perform([request])

        return (request.results ?? []).compactMap { observation in
            // 置信度属于整行文字。区域名与进度数字合并时，先保留候选，再校验已知的词和位置。
            guard let candidate = observation.topCandidates(1).first, candidate.confidence >= 0.25 else { return nil }
            let normalized = Self.normalize(candidate.string)
            let frame: CGRect
            let name: String
            if let word = words.first(where: { $0.normalized == normalized }) {
                name = word.name
                frame = observation.boundingBox
            } else if let word = words.lazy.compactMap({ word -> (String, CGRect)? in
                guard normalized.contains(word.normalized),
                      let range = Self.labelRange(word.name, in: candidate.string, wholeWord: match == .word),
                      let wordFrame = try? candidate.boundingBox(for: range) else { return nil }
                return (word.name, wordFrame.boundingBox)
            }).first {
                (name, frame) = word
            } else {
                return nil
            }
            guard !frame.isEmpty else { return nil }
            let bounds = CGRect(x: (pixels.minX + frame.minX * pixels.width) / width,
                                y: (pixels.minY + (1 - frame.maxY) * pixels.height) / height,
                                width: frame.width * pixels.width / width,
                                height: frame.height * pixels.height / height)
            return Label(name: name, bounds: bounds, exact: Self.normalize(name) == normalized, confidence: candidate.confidence)
        }
    }

    /// 图标旁的「传送」可与快捷键合并识别，但「传送锚点」中的子串仍是地名。
    private static func labelRange(_ name: String, in text: String, wholeWord: Bool) -> Range<String.Index>? {
        var end = text.endIndex
        while let range = text.range(of: name, options: [.caseInsensitive, .widthInsensitive, .backwards],
                                     range: text.startIndex..<end) {
            if !wholeWord { return range }
            let previous = range.lowerBound == text.startIndex ? nil : text[text.index(before: range.lowerBound)]
            let next = range.upperBound == text.endIndex ? nil : text[range.upperBound]
            if previous?.isLetter != true && next?.isLetter != true { return range }
            end = range.lowerBound
        }
        return nil
    }

    func find(_ names: [String], in image: CGImage, region: CGRect, exact: Bool = false) throws -> MapScreenPoint? {
        try Task.checkCancellation()
        let clipped = region.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !clipped.isEmpty else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        request.regionOfInterest = clipped
        try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
        let normalized = names.map(Self.normalize).filter { !$0.isEmpty }
        let matches = request.results?.compactMap { observation -> (MapScreenPoint, Bool, Float)? in
            guard let found = observation.topCandidates(1).first, found.confidence >= 0.45 else { return nil }
            let text = Self.normalize(found.string)
            let exactMatch = normalized.contains(text)
            guard exactMatch || (!exact && normalized.contains(where: { text.contains($0) })) else { return nil }
            let box = observation.boundingBox
            let center = CGPoint(x: clipped.minX + box.midX * clipped.width, y: clipped.minY + box.midY * clipped.height)
            return (MapScreenPoint(x: center.x, y: 1 - Double(center.y)),
                    exactMatch, found.confidence)
        }
        return matches?.max { left, right in
            if left.1 != right.1 { return right.1 }
            return left.2 < right.2
        }?.0
    }

    /// 依次核对候选图标旁的文字，跳过空白、箭头和无法识别的行。
    func firstTeleportLabel(in image: CGImage, regions: [CGRect]) throws -> (region: CGRect, text: String)? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        request.usesLanguageCorrection = false
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        for region in regions {
            try Task.checkCancellation()
            let pixels = CGRect(x: region.minX * bounds.width, y: region.minY * bounds.height,
                                width: region.width * bounds.width, height: region.height * bounds.height)
                .integral.intersection(bounds)
            guard !pixels.isEmpty, let row = image.cropping(to: pixels) else { continue }
            try VNImageRequestHandler(cgImage: row, orientation: .up).perform([request])
            if let text = request.results?.compactMap({ $0.topCandidates(1).first })
                .first(where: { $0.confidence >= 0.45 && Self.normalize($0.string).count > 1 })?.string {
                return (region, text)
            }
        }
        return nil
    }

    /// 只读取指定槽位的文字，将候选交给角色表做精确匹配。
    func avatarNames(in image: CGImage, region: CGRect) throws -> [String] {
        try Task.checkCancellation()
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let pixels = region.applying(.init(scaleX: bounds.width, y: bounds.height)).integral.intersection(bounds)
        guard !pixels.isEmpty, let row = image.cropping(to: pixels) else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: row, orientation: .up).perform([request])
        return (request.results ?? []).flatMap { $0.topCandidates(2) }
            .filter { $0.confidence >= 0.45 }.sorted { $0.confidence > $1.confidence }.map(\.string)
    }

    func partyLabels(in image: CGImage, region: CGRect) throws -> [Label] {
        try Task.checkCancellation()
        let width = CGFloat(image.width), height = CGFloat(image.height)
        let pixels = region.applying(.init(scaleX: width, y: height)).integral
            .intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !pixels.isEmpty, let crop = image.cropping(to: pixels) else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: crop, orientation: .up).perform([request])
        return (request.results ?? []).compactMap { row in
            guard let candidate = row.topCandidates(1).first, candidate.confidence >= 0.55 else { return nil }
            let name = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.utf16.count <= 64 else { return nil }
            let box = row.boundingBox
            let bounds = CGRect(x: (pixels.minX + box.minX * pixels.width) / width,
                                y: (pixels.minY + (1 - box.maxY) * pixels.height) / height,
                                width: box.width * pixels.width / width, height: box.height * pixels.height / height)
            return Label(name: name, bounds: bounds, exact: true, confidence: candidate.confidence)
        }
    }

    private static func normalize(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }
}
