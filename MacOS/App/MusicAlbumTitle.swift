import CoreGraphics
import Foundation
import Vision

/// 读取当前选中的曲名，用来确认切换成功和专辑已经轮转一圈。
enum MusicAlbumTitle {
    static func read(in image: CGImage) throws -> String? {
        try Task.checkCancellation()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        request.usesLanguageCorrection = false
        request.regionOfInterest = CGRect(x: 0.17, y: 0.64, width: 0.39, height: 0.10)
        try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
        return request.results?.sorted { $0.boundingBox.height > $1.boundingBox.height }
            .compactMap { $0.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty && !$0.contains("乐曲时长") && !$0.contains("樂曲時長") }
    }
}
