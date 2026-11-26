import Foundation
import Observation

/// 使用 Windows 卡片的默认值，本机设置保存到 UserDefaults。
@MainActor
@Observable
final class QuickTeleportSettings {
    enum Delay: String {
        case list = "TeleportListClickDelay"
        case panel = "WaitTeleportPanelDelay"

        init?(binding: String?) {
            guard let binding, binding.hasPrefix("Config.QuickTeleportConfig.") else { return nil }
            self.init(rawValue: String(binding.dropFirst("Config.QuickTeleportConfig.".count)))
        }

        var label: String {
            switch self {
            case .list: "点击候选列表传送点的间隔时间（毫秒）"
            case .panel: "等待右侧传送弹出界面的时间（毫秒）"
            }
        }

        var defaultValue: Int { self == .list ? 200 : 50 }
        var defaultsKey: String { "QuickTeleport." + rawValue }
    }

    private static let enabledKey = "QuickTeleport.Enabled"
    private static let holdKey = "QuickTeleport.HotkeyTpEnabled"
    private(set) var enabled = UserDefaults.standard.bool(forKey: QuickTeleportSettings.enabledKey)
    var requiresHeldShortcut = UserDefaults.standard.bool(forKey: QuickTeleportSettings.holdKey) {
        didSet { UserDefaults.standard.set(requiresHeldShortcut, forKey: Self.holdKey) }
    }
    private var listDelay = initialDelay(.list)
    private var panelDelay = initialDelay(.panel)

    func setEnabled(_ enabled: Bool) {
        self.enabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
    }

    subscript(delay: Delay) -> Int {
        get { delay == .list ? listDelay : panelDelay }
        set {
            let milliseconds = Self.clamp(newValue)
            if delay == .list { listDelay = milliseconds }
            else { panelDelay = milliseconds }
            UserDefaults.standard.set(milliseconds, forKey: delay.defaultsKey)
        }
    }

    private static func initialDelay(_ delay: Delay) -> Int {
        clamp((UserDefaults.standard.object(forKey: delay.defaultsKey) as? Int) ?? delay.defaultValue)
    }

    private static func clamp(_ milliseconds: Int) -> Int {
        min(max(0, milliseconds), Int(Int32.max))
    }
}
