import Foundation

/// 原版 KeyMouseScript 中的时间是相对录制开始的毫秒，位置是录制桌面的像素。
struct CombatRecording: Decodable, Sendable {
    struct Event: Decodable, Sendable {
        enum Kind: Int, Decodable, Sendable {
            case keyDown, keyUp, mouseMoveTo, mouseMoveBy, mouseDown, mouseUp, mouseWheel
        }

        let type: Kind
        let keyCode: Int?
        let mouseX: Int?
        let mouseY: Int?
        let mouseButton: String?
        let time: Double
        let cameraOrientation: Int?
    }

    struct Info: Decodable, Sendable {
        let name: String?
        let x: Int?
        let y: Int?
        let width: Int?
        let height: Int?
        let recordDpi: Double?
    }

    let macroEvents: [Event]
    let info: Info?

    func commands() throws -> [MapCombatCommands.Command] {
        guard !macroEvents.isEmpty else { throw MapRouteError("键鼠录制中没有事件。") }
        var previous = 0.0
        var commands = [MapCombatCommands.Command]()
        func append(_ action: MapCombatCommands.Action) {
            commands.append(.init(target: .current, action: action, rounds: []))
        }

        for event in macroEvents {
            guard event.time.isFinite, event.time >= previous, event.time <= 3_600_000 else {
                throw MapRouteError("键鼠录制时间轴无效。")
            }
            let instant = Duration.milliseconds(event.time)
            previous = event.time
            append(.atTime(instant))
            switch event.type {
            case .keyDown, .keyUp:
                guard let key = event.keyCode.flatMap(CombatInput.init(windowsCode:)) else {
                    throw MapRouteError("键鼠录制包含 macOS 无法映射的键码。")
                }
                append(event.type == .keyDown ? .down(key) : .up(key))
            case .mouseDown, .mouseUp, .mouseMoveTo:
                if let x = event.mouseX, let y = event.mouseY {
                    let (u, v) = try normalizedPosition(x: x, y: y)
                    append(.cursor(x: u, y: v))
                } else if event.type == .mouseMoveTo {
                    throw MapRouteError("键鼠录制缺少鼠标位置。")
                }
                if event.type != .mouseMoveTo {
                    guard let name = event.mouseButton, let button = CombatInput.mouse(named: name) else {
                        throw MapRouteError("键鼠录制包含不支持的鼠标按钮。")
                    }
                    append(event.type == .mouseDown ? .down(button) : .up(button))
                }
            case .mouseMoveBy:
                let dpi = info?.recordDpi ?? 1
                guard dpi.isFinite, dpi > 0, let x = event.mouseX, let y = event.mouseY,
                      let dx = Int32(exactly: (Double(x) / dpi).rounded()),
                      let dy = Int32(exactly: (Double(y) / dpi).rounded()) else {
                    throw MapRouteError("键鼠录制的相对移动坐标无效。")
                }
                append(.recordedMovement(x: dx, y: dy, heading: event.cameraOrientation))
            case .mouseWheel:
                guard let delta = event.mouseY.flatMap({ Int32(exactly: $0 / 120) }) else {
                    throw MapRouteError("键鼠录制缺少有效的滚轮方向。")
                }
                if delta != 0 { append(.scroll(delta)) }
            }
        }
        return commands
    }

    private func normalizedPosition(x: Int, y: Int) throws -> (Double, Double) {
        guard let info, let width = info.width, let height = info.height, width > 0, height > 0 else {
            throw MapRouteError("录制绝对坐标缺少原窗口尺寸。")
        }
        let u = (Double(x) - Double(info.x ?? 0)) / Double(width)
        let v = (Double(y) - Double(info.y ?? 0)) / Double(height)
        guard (0...1).contains(u), (0...1).contains(v) else {
            throw MapRouteError("键鼠录制包含原神窗口外的鼠标位置。")
        }
        return (u, v)
    }
}

extension CombatInput {
    /// Windows 的录制策略使用数字 VK 值，文本策略仍使用同一个按键名称映射。
    init?(windowsCode code: Int) {
        let name: String
        switch code {
        case 0x30...0x39, 0x41...0x5A:
            guard let scalar = UnicodeScalar(code) else { return nil }
            name = String(scalar)
        case 0x70...0x7B: name = "f\(code - 0x6F)"
        default:
            guard let known = Self.windowsKeyNames[code] else { return nil }
            name = known
        }
        self.init(named: name)
    }

    private static let windowsKeyNames: [Int: String] = [
        0x01: "lbutton", 0x02: "rbutton", 0x04: "mbutton", 0x08: "back", 0x09: "tab",
        0x0D: "enter", 0x10: "shift", 0x11: "ctrl", 0x12: "alt", 0x1B: "escape",
        0x20: "space", 0x21: "prior", 0x22: "next", 0x23: "end", 0x24: "home",
        0x25: "left", 0x26: "up", 0x27: "right", 0x28: "down", 0x2E: "delete",
        0xA0: "lshift", 0xA1: "rshift", 0xA2: "lcontrol", 0xA3: "rcontrol", 0xA4: "lmenu", 0xA5: "rmenu",
        0xBA: "oem_1", 0xBB: "oem_plus", 0xBC: "oem_comma", 0xBD: "oem_minus", 0xBE: "oem_period",
        0xBF: "oem_2", 0xC0: "oem_3", 0xDB: "oem_4", 0xDC: "oem_5", 0xDD: "oem_6", 0xDE: "oem_7"
    ]
}
