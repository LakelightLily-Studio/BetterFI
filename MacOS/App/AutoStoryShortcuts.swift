import AppKit
import Carbon.HIToolbox
import Observation

/// 原版快捷键页中的两个实时触发开关。仅观察用户实际按下的键，不吞掉游戏事件。
@MainActor
@Observable
final class AutoStoryShortcuts {
    enum Item: String, CaseIterable, Identifiable {
        case story
        case hangout

        var id: String { rawValue }
        var title: String { self == .story ? "自动剧情开关" : "自动邀约开关" }
        var setting: AutoStorySettings.Key { self == .story ? .enabled : .hangout }
    }

    /// 按物理键码保存，标签保留录入时的键盘布局。支持键盘与鼠标侧键。
    private struct Shortcut: Codable, Sendable {
        let code: UInt16
        let modifiers: UInt
        let mouse: Bool
        let label: String

        func matches(_ other: Shortcut) -> Bool {
            code == other.code && modifiers == other.modifiers && mouse == other.mouse
        }

        nonisolated init?(_ event: NSEvent) {
            let isMouse = event.type == .otherMouseDown
            guard isMouse || (event.type == .keyDown && !event.isARepeat) else { return nil }
            if let source = event.cgEvent,
               source.getIntegerValueField(.eventSourceUserData) == PlayCoverGame.syntheticInputTag { return nil }
            mouse = isMouse
            code = isMouse ? UInt16(clamping: event.buttonNumber) : event.keyCode
            let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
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
            message = "该快捷键已用于另一个自动剧情开关。"
            return true
        }
        values[editing.rawValue] = shortcut
        save()
        endEditing()
        return true
    }

    private func handle(_ shortcut: Shortcut) {
        guard let model, model.gameWindowIsForeground, model.captureStarted,
              let item = Item.allCases.first(where: { values[$0.rawValue]?.matches(shortcut) == true }) else { return }
        let enabled = !model.storySettings.enabled(item.setting)
        model.setStorySetting(item.setting, value: String(enabled))
        model.presentMessage("\(item.title)已\(enabled ? "开启" : "关闭")")
    }
}

private extension Character {
    var isASCIIControl: Bool { asciiValue.map { $0 < 32 || $0 == 127 } ?? false }
}
