import Foundation

/// 凯瑟琳的委托与派遣选项各自绑定开关和后续操作。
enum AutoStoryService: String, Codable, Hashable, Sendable {
    case daily
    case expedition

    var setting: AutoStorySettings.Key {
        switch self {
        case .daily: return .daily
        case .expedition: return .expedition
        }
    }

    var title: String {
        switch self {
        case .daily: return "领取每日委托奖励"
        case .expedition: return "探索派遣"
        }
    }

    /// 完整服务词能识别白色文字。高亮文字保留原版对单个关键词的容错。
    static func recognize(_ text: String, orange: Bool) -> Self? {
        let label = text.filter { !$0.isWhitespace && !$0.isPunctuation }
        if label.contains("领取"), label.contains("委托"), label.contains("奖励") { return .daily }
        if label.contains("探索派遣") || label.contains("派遣探索") { return .expedition }

        guard orange else { return nil }
        if label.contains("每日") || label.contains("委托奖励") { return .daily }
        if label == "派遣" || label == "探索" { return .expedition }
        return nil
    }
}
