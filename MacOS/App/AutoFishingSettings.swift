import Foundation

/// 独立钓鱼任务启动时复制配置，运行中编辑只影响下一次启动。
struct AutoFishingSettings: Sendable {
    /// 对应原版 FishingTimePolicy 的执行顺序，nil 表示保留当前游戏时间。
    enum Policy: String, CaseIterable, Sendable {
        case all = "全天", day = "白天", night = "夜晚", unchanged = "不调"

        var hours: [Int?] {
            switch self {
            case .all: [7, 19]
            case .day: [7]
            case .night: [19]
            case .unchanged: [nil]
            }
        }
    }

    /// 原版 NumberBox 的绑定路径及取值范围。
    enum Timeout: String, CaseIterable, Sendable {
        case bite = "Config.AutoFishingConfig.AutoThrowRodTimeOut"
        case whole = "Config.AutoFishingConfig.WholeProcessTimeoutSeconds"

        var range: ClosedRange<Int> { self == .bite ? 5...60 : 0...1800 }
    }

    static let policyKey = "Config.AutoFishingConfig.FishingTimePolicy"
    var policy: Policy
    private var biteSeconds = 15
    private var wholeSeconds = 300

    /// 独立入口首次默认不调时间，兼容联机和已在钓鱼界面的场景。
    init(defaults: UserDefaults = .standard) {
        policy = defaults.string(forKey: Self.policyKey).flatMap(Policy.init(rawValue:)) ?? .unchanged
        for key in Timeout.allCases {
            if let value = defaults.object(forKey: key.rawValue) as? Int { self[key] = value }
        }
    }

    /// 手动输入和历史配置使用相同的边界。
    subscript(_ key: Timeout) -> Int {
        get { key == .bite ? biteSeconds : wholeSeconds }
        set {
            let seconds = min(key.range.upperBound, max(key.range.lowerBound, newValue))
            if key == .bite { biteSeconds = seconds } else { wholeSeconds = seconds }
        }
    }

    /// 与专辑设置一样存放在当前应用的偏好设置中。
    func save(to defaults: UserDefaults = .standard) {
        defaults.set(policy.rawValue, forKey: Self.policyKey)
        for key in Timeout.allCases { defaults.set(self[key], forKey: key.rawValue) }
    }
}
