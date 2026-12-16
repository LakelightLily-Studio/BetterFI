import Foundation

/// 一次拾取判断的结果，供自动循环跳过非目标交互。
struct PickDecision: Sendable {
    let shouldPick: Bool
    let reason: String

    static func pick(_ reason: String) -> Self { Self(shouldPick: true, reason: reason) }
    static func skip(_ reason: String) -> Self { Self(shouldPick: false, reason: reason) }
}

/// 按 Windows 名单优先级判断 OCR 文本，保留 macOS 的用户关键词漏字保护。
struct PickNameFilter: Sendable {
    enum Mode: String, Codable, Sendable {
        case blacklist
        case whitelist
    }

    private let enabled: Bool
    private let mode: Mode
    private let rules: PickNameRules?
    private let skipNonPickIcons: Bool
    private let ignoredKeywords: [String]
    private let fuzzyExcludedNames: [String]
    private let excludedNames: Set<String>
    private let allowedNames: Set<String>
    let routeNames: Set<String>?

    init(enabled: Bool, mode: Mode = .blacklist, rules: PickNameRules?, skipNonPickIcons: Bool = true,
         ignoredKeywords: String = "", excludedNames: String = "", fuzzyExcludedNames: String = "",
         allowedNames: String = "", routeNames: Set<String>? = nil) {
        self.routeNames = routeNames.map { Set($0.map(Self.normalize).filter { !$0.isEmpty && !Self.denied($0) }) }
        self.enabled = enabled
        self.mode = mode
        self.rules = rules
        self.skipNonPickIcons = skipNonPickIcons
        self.ignoredKeywords = Self.list(ignoredKeywords)
        self.fuzzyExcludedNames = Self.list(fuzzyExcludedNames)
        self.excludedNames = Set(Self.list(excludedNames))
        self.allowedNames = Set(Self.list(allowedNames))
    }

    /// 不需要 OCR 的结果直接返回；黑名单模式的精确允许项可覆盖图标排除。
    func decisionWithoutName(isExcludedIcon: Bool) -> PickDecision? {
        if routeNames != nil { return isExcludedIcon ? .skip("路线跳过非拾取图标") : nil }
        if skipNonPickIcons && isExcludedIcon && (!enabled || mode == .whitelist || allowedNames.isEmpty) {
            return .skip("检测到对话或设置类图标，已跳过")
        }
        if !enabled { return .pick("名称过滤已关闭") }
        if rules == nil { return .skip("无法加载内置拾取名单，已跳过；请重新构建应用") }
        return nil
    }

    func decide(_ rawText: String?, isExcludedIcon: Bool = false) -> PickDecision {
        if let decision = decisionWithoutName(isExcludedIcon: isExcludedIcon) { return decision }
        guard let text = rawText.map(Self.cleanOCR), !text.isEmpty else {
            return .skip("未识别到物品名称，已跳过")
        }
        if text.count <= 1 && text != "盐" && text != "糖" {
            return .skip("物品名称过短，已跳过：\(text)")
        }
        return decideName(text, isExcludedIcon: isExcludedIcon, fromOCR: true)
    }

    func decideNative(_ name: String) -> PickDecision {
        let text = Self.normalize(name)
        guard !text.isEmpty, name.utf16.count <= 256 else { return .skip("游戏内名称无效") }
        return decideName(text, isExcludedIcon: false, fromOCR: false)
    }

    private func decideName(_ text: String, isExcludedIcon: Bool, fromOCR: Bool) -> PickDecision {
        if let routeNames {
            return routeNames.contains(text) ? .pick("拾取：\(text)") : .skip("不在当前路线拾取名单：\(text)")
        }
        guard let rules else { return .skip("无法加载内置拾取名单，已跳过") }
        if Self.denied(text) {
            return .skip("命中内置排除规则：\(text)")
        }

        if mode == .whitelist {
            if excludedNames.contains(text) { return .skip("命中自定义不拾取名单：\(text)") }
            if allowedNames.contains(text) || rules.whitelist.contains(text) { return .pick("拾取：\(text)") }
            if fromOCR, let name = rules.fuzzyName(for: text, added: allowedNames, excluded: excludedNames) {
                return .pick("拾取：\(name)（模糊匹配「\(text)」）")
            }
            return .skip("不在拾取白名单：\(text)")
        }

        if allowedNames.contains(text) { return .pick("拾取：\(text)") }
        if skipNonPickIcons && isExcludedIcon { return .skip("检测到对话或设置类图标，已跳过") }
        if excludedNames.contains(text) || rules.blacklist.contains(text) { return .skip("命中不拾取名单：\(text)") }
        if let keyword = fuzzyExcludedNames.first(where: { text.range(of: $0, options: .literal) != nil }) {
            return .skip("命中模糊不拾取「\(keyword)」：\(text)")
        }
        if let keyword = ignoredKeywords.first(where: { text.range(of: $0, options: .literal) != nil }) {
            return .skip("命中忽略关键词「\(keyword)」：\(text)")
        }
        if fromOCR, let keyword = ignoredKeywords.first(where: { Self.matchesMissingFirstCharacter(text, keyword: $0) }) {
            return .skip("识别为「\(text)」，可能漏读了「\(keyword)」的首字，已跳过")
        }
        return .pick("拾取：\(text)")
    }

    /// 仅在中文名称整体等于用户关键词去掉首字后的结果时，按漏读处理。
    private static func matchesMissingFirstCharacter(_ text: String, keyword: String) -> Bool {
        keyword.count >= 3 && keyword.dropFirst() == text && keyword.allSatisfy(isChinese)
    }

    private static func list(_ text: String) -> [String] {
        text.split(whereSeparator: { ",，;；".contains($0) || $0.isNewline })
            .map { normalize(String($0)) }
            .filter { !$0.isEmpty }
    }

    private static func isChinese(_ character: Character) -> Bool {
        character.unicodeScalars.count == 1 && character.unicodeScalars.allSatisfy { (0x4E00...0x9FFF).contains($0.value) }
    }

    /// 与 Windows 一致，去除 OCR 首尾杂点并补齐单边引号。
    private static func cleanOCR(_ rawText: String) -> String {
        let text = normalize(rawText)
        guard let start = text.firstIndex(where: { $0 == "「" || isChinese($0) }),
              let end = text.lastIndex(where: { $0 == "」" || $0 == "！" || isChinese($0) }), start <= end else { return "" }
        let cleaned = text[start...end]
        switch (cleaned.contains("「"), cleaned.contains("」")) {
        case (true, false): return cleaned + "」"
        case (false, true): return "「" + cleaned
        default: return String(cleaned)
        }
    }

    private static func normalize(_ text: String) -> String {
        String(text
            .replacingOccurrences(of: "【", with: "「")
            .replacingOccurrences(of: "】", with: "」")
            .replacingOccurrences(of: "[", with: "「")
            .replacingOccurrences(of: "]", with: "」")
            .filter { !$0.isWhitespace })
    }

    private static let blockedGroups = ["长时间", "聚所", "叮铃", "眶螂", "西风成垒", "望崖营壁", "魔女的花园", "月谕圣牌"].map { [$0] }
        + ["声望", "回声", "悬木人", "流泉"].map { ["我在", $0] } + [["霜月", "坊"], ["蛋卷", "坊"]]

    private static func denied(_ text: String) -> Bool {
        blockedGroups.contains { $0.allSatisfy(text.contains) }
    }
}
