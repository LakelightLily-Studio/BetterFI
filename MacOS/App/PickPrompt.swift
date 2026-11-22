/// 模板匹配结果，供界面显示和输入决策使用。坐标均为原截图像素。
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
}
