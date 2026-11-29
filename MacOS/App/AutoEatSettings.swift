import Foundation
import Observation

/// 保存实时触发页上的自动吃药开关和两项间隔。
@MainActor
@Observable
final class AutoEatSettings {
    enum Interval: String {
        case check = "CheckInterval"
        case eat = "EatInterval"

        init?(binding: String?) {
            guard let binding, binding.hasPrefix("Config.AutoEatConfig.") else { return nil }
            self.init(rawValue: String(binding.dropFirst("Config.AutoEatConfig.".count)))
        }

        var label: String {
            switch self {
            case .check: "触发时间间隔（毫秒）"
            case .eat: "吃药时间间隔（毫秒）"
            }
        }

        var defaultValue: Int { self == .check ? 150 : 1000 }
        var defaultsKey: String { "AutoEat." + rawValue }
    }

    private static let enabledKey = "AutoEat.Enabled"
    private(set) var enabled = UserDefaults.standard.bool(forKey: AutoEatSettings.enabledKey)
    private var checkInterval = initial(.check)
    private var eatInterval = initial(.eat)

    func setEnabled(_ enabled: Bool) {
        self.enabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
    }

    subscript(interval: Interval) -> Int {
        get { interval == .check ? checkInterval : eatInterval }
        set {
            let milliseconds = Self.clamp(newValue)
            if interval == .check { checkInterval = milliseconds }
            else { eatInterval = milliseconds }
            UserDefaults.standard.set(milliseconds, forKey: interval.defaultsKey)
        }
    }

    private static func initial(_ interval: Interval) -> Int {
        clamp((UserDefaults.standard.object(forKey: interval.defaultsKey) as? Int) ?? interval.defaultValue)
    }

    private static func clamp(_ milliseconds: Int) -> Int {
        min(max(0, milliseconds), Int(Int32.max))
    }
}
