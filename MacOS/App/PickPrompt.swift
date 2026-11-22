/// 模板匹配结果，供界面显示和输入决策使用。
struct PickPrompt: Decodable, Sendable {
    let detected: Bool
    let score: Double
    let isTransitioning: Bool
}
