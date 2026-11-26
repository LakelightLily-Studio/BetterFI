import AppKit
import Carbon.HIToolbox
import Observation

/// 原版快捷键页中的实时触发快捷键。仅观察用户在游戏中实际按下的键。
@MainActor
@Observable
final class AutoStoryShortcuts {
    enum Item: String, CaseIterable, Identifiable {
        case story
        case hangout
        case quickTeleportToggle
        case quickTeleportHold
        case mapMask

        var id: String { rawValue }
        var title: String {
            switch self {
            case .story: "自动剧情开关"
            case .hangout: "自动邀约开关"
            case .quickTeleportToggle: "快速传送开关"
            case .quickTeleportHold: "手动触发快速传送（按住起效）"
            case .mapMask: "地图遮罩开关"
            }
        }
    }

    /// 按物理键码保存，标签保留录入时的键盘布局。支持键盘与鼠标侧键。
    private struct Shortcut: Codable, Sendable {
        private static let modifierMask: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
        let code: UInt16
        let modifiers: UInt
        let mouse: Bool
        let label: String

        func matches(_ other: Shortcut) -> Bool {
            code == other.code && modifiers == other.modifiers && mouse == other.mouse
        }

        var isHeld: Bool {
            let flags = CGEventSource.flagsState(.hidSystemState).rawValue
            guard flags & UInt64(Self.modifierMask.rawValue) == UInt64(modifiers) else { return false }
            if mouse, let button = CGMouseButton(rawValue: UInt32(code)) {
                return CGEventSource.buttonState(.hidSystemState, button: button)
            }
            return !mouse && CGEventSource.keyState(.hidSystemState, key: code)
        }

        nonisolated init?(_ event: NSEvent) {
            let isMouse = event.type == .otherMouseDown
            guard isMouse || (event.type == .keyDown && !event.isARepeat) else { return nil }
            if let source = event.cgEvent,
               source.getIntegerValueField(.eventSourceUserData) == PlayCoverGame.syntheticInputTag { return nil }
            mouse = isMouse
            code = isMouse ? UInt16(clamping: event.buttonNumber) : event.keyCode
            let flags = event.modifierFlags.intersection(Self.modifierMask)
            modifiers = flags.rawValue
            let key: String
            if isMouse {
                key = "鼠标键 \(event.buttonNumber + 1)"
            } else if let special = event.specialKey {
                let specialLabels: [NSEvent.SpecialKey: String] = [
                    .upArrow: "↑", .downArrow: "↓", .leftArrow: "←", .rightArrow: "→",
                    .delete: "⌫", .deleteForward: "⌦", .home: "Home", .end: "End"
                ]
                let number = Int(special.rawValue) - Int(NSEvent.SpecialKey.f1.rawValue) + 1
                if let label = specialLabels[special] { key = label }
                else if (1...20).contains(number) { key = "F\(number)" }
                else { return nil }
            } else {
                switch Int(event.keyCode) {
                case kVK_Space: key = "空格"
                case kVK_Return, kVK_ANSI_KeypadEnter: key = "回车"
                case kVK_Tab: key = "Tab"
                case kVK_Delete: key = "⌫"
                default:
                    guard let value = event.charactersIgnoringModifiers,
                          !value.isEmpty, value.allSatisfy({ !$0.isWhitespace && !$0.isNewline && !$0.isASCIIControl }) else { return nil }
                    key = value.uppercased()
                }
            }
            label = (flags.contains(.control) ? "⌃" : "") + (flags.contains(.option) ? "⌥" : "")
                + (flags.contains(.shift) ? "⇧" : "") + (flags.contains(.command) ? "⌘" : "") + key
        }
    }

    private static let defaultsKey = "AutoStoryShortcuts"
    private var values = UserDefaults.standard.data(forKey: defaultsKey)
        .flatMap { try? JSONDecoder().decode([String: Shortcut].self, from: $0) } ?? [:]
    private(set) var editing: Item?
    private(set) var message = ""
    @ObservationIgnored private weak var model: GameProbeModel?
    @ObservationIgnored private var localMonitor: Any?
    @ObservationIgnored private var globalMonitor: Any?

    func attach(to model: GameProbeModel) {
        self.model = model
        installMonitors()
    }

    func label(for item: Item) -> String { values[item.rawValue]?.label ?? "未设置" }
    var isTeleportShortcutHeld: Bool { values[Item.quickTeleportHold.rawValue]?.isHeld == true }

    func edit(_ item: Item) {
        editing = item
        message = "请按下键盘键或鼠标侧键。Esc 取消。"
        installMonitors()
    }

    func endEditing() {
        guard editing != nil else { return }
        editing = nil
        message = ""
        installMonitors()
    }

    func clear(_ item: Item) {
        values[item.rawValue] = nil
        message = ""
        save()
        installMonitors()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(values) { UserDefaults.standard.set(data, forKey: Self.defaultsKey) }
    }

    private func installMonitors() {
        if editing == nil, values.isEmpty {
            if let localMonitor { NSEvent.removeMonitor(localMonitor) }
            if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
            localMonitor = nil
            globalMonitor = nil
            return
        }
        let events: NSEvent.EventTypeMask = [.keyDown, .otherMouseDown]
        if localMonitor == nil {
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
                let escape = event.type == .keyDown && Int(event.keyCode) == kVK_Escape
                let shortcut = Shortcut(event)
                let handled = MainActor.assumeIsolated { self?.record(shortcut, escape: escape) == true }
                return handled ? nil : event
            }
        }
        if globalMonitor == nil, !values.isEmpty {
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: events) { [weak self] event in
                guard let shortcut = Shortcut(event) else { return }
                Task { @MainActor in self?.handle(shortcut) }
            }
        }
    }

    private func record(_ shortcut: Shortcut?, escape: Bool) -> Bool {
        guard let editing else { return false }
        if escape { endEditing(); return true }
        guard let shortcut else { return false }
        if values.contains(where: { $0.key != editing.rawValue && $0.value.matches(shortcut) }) {
            message = "该快捷键已用于另一个实时触发操作。"
            return true
        }
        values[editing.rawValue] = shortcut
        save()
        endEditing()
        return true
    }

    private func handle(_ shortcut: Shortcut) {
        guard let model, model.gameWindowIsForeground,
              let item = Item.allCases.first(where: { values[$0.rawValue]?.matches(shortcut) == true }) else { return }
        let enabled: Bool
        switch item {
        case .story, .hangout:
            let setting: AutoStorySettings.Key = item == .story ? .enabled : .hangout
            enabled = !model.storySettings.enabled(setting)
            model.setStorySetting(setting, value: String(enabled))
        case .quickTeleportToggle:
            enabled = !model.quickTeleportSettings.enabled
            model.setQuickTeleportEnabled(enabled)
        case .quickTeleportHold:
            return
        case .mapMask:
            enabled = !model.mapMask.enabled
            model.setMapMaskEnabled(enabled)
        }
        model.presentMessage("\(item.title)已\(enabled ? "开启" : "关闭")")
    }
}

private extension Character {
    var isASCIIControl: Bool { asciiValue.map { $0 < 32 || $0 == 127 } ?? false }
}
