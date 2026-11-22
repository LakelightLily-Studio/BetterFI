import Foundation

/// 从当前应用随附的 Windows 资源包加载名单，每次运行只需读取一次。
struct PickNameRules: Sendable {
    let blacklist: Set<String>
    let whitelist: Set<String>
    private let fuzzyByLength: [Int: [FuzzyRule]]

    init(resources: URL) throws {
        let directory = resources.appending(path: "Recognition/PickRules")
        let decoder = JSONDecoder()
        blacklist = Set(try decoder.decode([String].self, from: Data(contentsOf: directory.appending(path: "default_pick_black_lists.json"))))
        whitelist = Set(try decoder.decode([String].self, from: Data(contentsOf: directory.appending(path: "default_pick_white_lists.json"))))
        let fuzzy = try decoder.decode([String: String?].self, from: Data(contentsOf: directory.appending(path: "default_pick_fuzzy_white_lists.json")))
        let rules = fuzzy.compactMap { pattern, name in name.flatMap { FuzzyRule(pattern: pattern, name: $0) } }
        fuzzyByLength = Dictionary(grouping: rules, by: { $0.pattern.count }).mapValues { entries in
            entries.sorted { ($0.wildcardCount, $0.name) < ($1.wildcardCount, $1.name) }
        }
    }

    /// 只允许 〇 替代同位置的一个字；被用户排除的目标不会参与匹配。
    func fuzzyName(for text: String, added: Set<String>, excluded: Set<String>) -> String? {
        guard let rules = fuzzyByLength[text.utf16.count] else { return nil }
        return rules.first { rule in
            (whitelist.contains(rule.name) || added.contains(rule.name)) && !excluded.contains(rule.name) &&
                zip(rule.pattern, text.utf16).allSatisfy { pattern, observed in
                    pattern == FuzzyRule.wildcard || pattern == observed
                }
        }?.name
    }

    private struct FuzzyRule: Sendable {
        static let wildcard: UInt16 = 0x3007
        let pattern: [UInt16]
        let name: String
        let wildcardCount: Int

        init?(pattern: String, name: String) {
            let units = Array(pattern.utf16)
            let count = units.filter { $0 == Self.wildcard }.count
            guard units.count == name.utf16.count, units.count <= 64, count > 0, count < units.count,
                  !name.utf16.contains(Self.wildcard),
                  zip(units, name.utf16).allSatisfy({ expected, actual in expected == Self.wildcard || expected == actual }) else {
                return nil
            }
            self.pattern = units
            self.name = name
            wildcardCount = count
        }
    }
}
