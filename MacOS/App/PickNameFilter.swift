import Foundation

/// 一次拾取判断的结果，供自动循环跳过非目标交互。
struct PickDecision: Sendable {
    let shouldPick: Bool
    let reason: String

    static func pick(_ reason: String) -> Self { Self(shouldPick: true, reason: reason) }
    static func skip(_ reason: String) -> Self { Self(shouldPick: false, reason: reason) }
}

/// 将 Windows 自动拾取的单字过滤、内置排除词和用户关键词应用到 OCR 文本。
struct PickNameFilter: Sendable {
    let enabled: Bool
    let ignoredKeywords: [String]

    init(enabled: Bool, ignoredKeywords: String) {
        self.enabled = enabled
        self.ignoredKeywords = ignoredKeywords
            .split(whereSeparator: { $0 == "," || $0 == "，" || $0 == "\n" || $0 == ";" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    func decide(_ rawText: String?) -> PickDecision {
        guard enabled else { return .pick("名称过滤已关闭") }
        guard let text = rawText.map(Self.normalize), !text.isEmpty else {
            return .skip("未识别到物品名称，已跳过")
        }
        if text.count <= 1 && text != "盐" && text != "糖" {
            return .skip("物品名称过短，已跳过：\(text)")
        }
        if Self.denied(text) {
            return .skip("命中内置排除规则：\(text)")
        }
        if let keyword = ignoredKeywords.first(where: { text.contains($0) }) {
            return .skip("命中忽略关键词「\(keyword)」：\(text)")
        }
        return .pick("拾取：\(text)")
    }

    private static func normalize(_ text: String) -> String {
        String(text
            .replacingOccurrences(of: "【", with: "「")
            .replacingOccurrences(of: "】", with: "」")
            .replacingOccurrences(of: "[", with: "「")
            .replacingOccurrences(of: "]", with: "」")
            .filter { !$0.isWhitespace })
    }

    private static func denied(_ text: String) -> Bool {
        if text.contains("长时间") { return true }
        if text.contains("我在") && ["声望", "回声", "悬木人", "流泉"].contains(where: text.contains) { return true }
        if ["聚所", "叮铃", "眶螂", "西风成垒", "望崖营壁", "魔女的花园", "月谕圣牌"].contains(where: text.contains) { return true }
        if text.contains("霜月") && text.contains("坊") { return true }
        if text.contains("蛋卷") && text.contains("坊") { return true }
        return false
    }
}
