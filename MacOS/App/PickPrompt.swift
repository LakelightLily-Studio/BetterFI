/// 模板匹配结果，坐标为传给识别进程的画面像素。
struct PickPrompt: Decodable, Sendable {
    let detected: Bool
    let score: Double
    let x: Int
    let y: Int
    let textX: Int
    let textY: Int
    let textWidth: Int
    let textHeight: Int
    let isTransitioning: Bool
    let isExcludedIcon: Bool
    let isLKeyPresent: Bool
    let requiresScroll: Bool
    let text: String
    let confidence: Float
    var nameAttempted: Bool? = nil
    var nameEngine: String? = nil
    var nameHasVisibleText: Bool? = nil
    var matchMilliseconds: Int? = nil
    var nameMilliseconds: Int? = nil

    /// 将识别画面中的坐标换算为原始截图像素，供 OCR 裁剪使用。
    func scaled(xScale: Double, yScale: Double) -> Self {
        let left = Int((Double(textX) * xScale).rounded(.down))
        let top = Int((Double(textY) * yScale).rounded(.down))
        let right = Int((Double(textX + textWidth) * xScale).rounded(.up))
        let bottom = Int((Double(textY + textHeight) * yScale).rounded(.up))
        return Self(detected: detected, score: score,
                    x: Int((Double(x) * xScale).rounded()), y: Int((Double(y) * yScale).rounded()),
                    textX: left, textY: top, textWidth: right - left, textHeight: bottom - top,
                    isTransitioning: isTransitioning, isExcludedIcon: isExcludedIcon,
                    isLKeyPresent: isLKeyPresent, requiresScroll: requiresScroll,
                    text: text, confidence: confidence, nameAttempted: nameAttempted, nameEngine: nameEngine,
                    nameHasVisibleText: nameHasVisibleText,
                    matchMilliseconds: matchMilliseconds, nameMilliseconds: nameMilliseconds)
    }
}
