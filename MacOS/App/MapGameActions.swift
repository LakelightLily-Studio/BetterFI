import Carbon.HIToolbox
import CoreGraphics

/// 复用原版界面模板和操作顺序完成时间设置、重登和千星奇域往返。
@MainActor
final class MapGameActions {
    private let game: MapGameSession
    private let worker: MapRecognitionWorker
    private let text = MapTextReader()

    init(game: MapGameSession, worker: MapRecognitionWorker) {
        self.game = game
        self.worker = worker
    }

    func setTime(_ parameters: String) async throws {
        let (hour, minute, skipAnimation) = try Self.parseClock(parameters)
        try await game.key(kVK_Escape)
        _ = try await wait(for: \.menu, named: "派蒙菜单")
        try await game.click(reference(x: 50, y: 700))
        try await Task.sleep(for: .milliseconds(900))
        let clock = try await game.capture()
        guard try await text.find(["调整时间", "时间", "Time"], in: clock,
                                  region: CGRect(x: 0.04, y: 0.54, width: 0.93, height: 0.46)) != nil else {
            throw MapRouteError("未能核验游戏的时间设置界面。")
        }

        let end = Double((hour + 6) * 60 + minute - 20)
        for offset in [-960.0, -480, 0] {
            try await game.click(clockPoint(radius: 30, minutes: end + offset, frame: clock))
            try await Task.sleep(for: .milliseconds(90))
        }
        try await game.drag(from: clockPoint(radius: 150, minutes: end + 5, frame: clock),
                            to: clockPoint(radius: 300, minutes: end + 20.5, frame: clock))
        try await Task.sleep(for: .milliseconds(160))
        let confirmation = try await game.capture()
        guard let button = try await text.find(["确认", "Confirm"], in: confirmation,
                                               region: CGRect(x: 0.55, y: 0, width: 0.44, height: 0.30)) else {
            throw MapRouteError("未识别到时间调整确认按钮。")
        }
        try await game.click(button.location)
        if skipAnimation {
            try await Task.sleep(for: .milliseconds(100))
            try await game.click(reference(x: 200, y: 200))
        } else {
            try await Task.sleep(for: .seconds(3))
        }
        let (_, close) = try await wait(for: \.close, named: "时间设置关闭按钮", attempts: 35)
        try await game.click(close.location)
        _ = try await wait(for: \.main, named: "游戏主界面")
    }

    func relogin() async throws {
        try await game.key(kVK_Escape)
        let (frame, _) = try await wait(for: \.menu, named: "派蒙菜单")
        let scale = min(Double(frame.width) / 1920, 1)
        try await game.click(CGPoint(x: 50 * scale / Double(frame.width), y: 1 - 50 * scale / Double(frame.height)))
        let (_, confirm) = try await wait(for: \.exitConfirm, named: "退出确认")
        try await game.click(confirm.location)
        _ = try await wait(for: \.enterGame, named: "游戏登录页", attempts: 85)
        try await game.click(reference(x: 955, y: 666))
        _ = try await wait(for: \.main, named: "重登后的游戏主界面", attempts: 120)
    }

    func visitWonderland() async throws {
        try await game.key(kVK_F6)
        _ = try await wait(for: \.wonderland, named: "千星奇域")
        try await game.click(reference(x: 680, y: 310))
        let (_, enter) = try await wait(for: \.confirm, named: "前往大厅确认")
        try await game.click(enter.location)
        _ = try await wait(for: \.main, named: "千星奇域大厅", attempts: 90)
        try await game.key(kVK_Escape)
        let (_, back) = try await wait(for: \.backToTeyvat, named: "返回提瓦特")
        try await game.click(back.location)
        let (_, confirm) = try await wait(for: \.confirm, named: "返回提瓦特确认")
        try await game.click(confirm.location)
        _ = try await wait(for: \.main, named: "返回后的游戏主界面", attempts: 90)
    }

    /// 在游戏队伍配置中按名称选择预设，并回到主界面。
    func switchParty(named name: String) async throws {
        if game.nativeAvatars {
            let target = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !target.isEmpty, target.utf16.count <= 64 else { throw MapRouteError("队伍名称无效。") }
            try await game.withAvatarClient { client in
                _ = try await self.nativeParty(client, target: target)
            }
            return
        }
        try await game.key(kVK_ANSI_L)
        let (team, selector) = try await wait(for: \.partyChoose, named: "队伍配置")
        let nameRegion = CGRect(x: selector.x, y: max(0, 1 - selector.y - 0.04), width: 0.24, height: 0.09)
        if try await text.find([name], in: team, region: nameRegion) == nil {
            try await game.click(selector.location)
            _ = try await wait(for: \.partyList, named: "队伍列表")
            var found = false
            for _ in 0..<10 {
                let screen = try await game.capture()
                if let row = try await text.find([name], in: screen, region: CGRect(x: 0, y: 0.08, width: 0.46, height: 0.83)) {
                    try await game.click(row.location)
                    found = true
                    break
                }
                try game.scroll(-4, at: CGPoint(x: 0.23, y: 0.55))
                try await Task.sleep(for: .milliseconds(350))
            }
            guard found else { throw MapRouteError("队伍列表中找不到「\(name)」。") }
            let (_, confirm) = try await wait(for: \.partyListConfirm, named: "确认所选队伍")
            try await game.click(confirm.location)
            let (_, apply) = try await wait(for: \.partyApply, named: "出战按钮")
            try await game.click(apply.location)
            try await Task.sleep(for: .milliseconds(450))
        }
        try await game.key(kVK_Escape)
        _ = try await wait(for: \.main, named: "换队后主界面")
    }

    /// 换队拾取前必须识别原队伍，才能在拾取后恢复。
    func currentPartyName() async throws -> String? {
        if game.nativeAvatars {
            return try await game.withAvatarClient { client in try await self.nativeParty(client, target: nil) }
        }
        try await game.key(kVK_ANSI_L)
        let (image, selector) = try await wait(for: \.partyChoose, named: "队伍配置")
        let region = CGRect(x: selector.x + 0.005, y: max(0, selector.y - 0.022), width: 0.14, height: 0.045)
        let name = try await text.firstTeleportLabel(in: image, regions: [region])?.text
        try await game.key(kVK_Escape)
        _ = try await wait(for: \.main, named: "队伍配置返回后的主界面")
        return name?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 用原版低血量像素位置或复苏按钮确认需要恢复。
    func needsHealing() async throws -> Bool {
        if game.nativeAvatars, let state = try await game.withAvatarClient({ try await $0.avatarState() }),
           let active = state.active, active.health.source == .hud {
            return active.health.needsRecovery || state.canRevive
        }
        let frame = try await game.capture()
        let state = try await worker.recognize(MapActionInterface.self, command: .actionInterface, image: frame)
        if state.main != nil { return state.lowHealth }
        if let revive = try await text.find(["复苏", "Revive"], in: frame, region: CGRect(x: 0.20, y: 0, width: 0.60, height: 0.25)) {
            try await game.click(revive.location)
            _ = try await wait(for: \.main, named: "复苏后主界面", attempts: 60)
            return true
        }
        return false
    }

    private func nativeParty(_ client: FaritoneRouteTelemetry, target: String?) async throws -> String {
        func world() async throws -> FaritoneAvatar {
            for _ in 0..<15 {
                try Task.checkCancellation()
                guard game.isFocused else { throw MapGameSession.FocusLost() }
                if let snapshot = try await client.avatarState(), snapshot.active != nil { return snapshot }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw MapRouteError("Faritone 无法读取队伍 HUD，已停止换队。")
        }
        func open() async throws -> (String, MapScreenPoint) {
            try game.prepareTelemetryRouteInput()
            try await client.openParty()
            let (image, selector) = try await wait(for: \.partyChoose, named: "队伍配置")
            let region = CGRect(x: selector.x + 0.005, y: max(0, selector.y - 0.025), width: 0.18, height: 0.05)
            let labels = try await text.partyLabels(in: image, region: region)
            guard labels.count == 1, let label = labels.first, try await client.verifyPartyLabel(label.name) else {
                throw MapRouteError("队伍名无法与 Faritone 队伍页文字唯一匹配。")
            }
            return (label.name, selector)
        }
        func close() async throws {
            try await game.key(kVK_Escape)
            _ = try await wait(for: \.main, named: "队伍配置返回后的主界面")
        }
        let initial = try await world()
        let (original, selector) = try await open()
        guard let target, target != original else {
            try await close()
            guard try await world().scene_id == initial.scene_id else { throw MapRouteError("读取队伍时场景已变化。") }
            return original
        }
        try await game.click(selector.location)
        _ = try await wait(for: \.partyList, named: "队伍列表")
        var selected = false
        for _ in 0..<10 {
            let screen = try await game.capture()
            let labels = try await text.partyLabels(in: screen, region: CGRect(x: 0, y: 0.08, width: 0.46, height: 0.83))
            let candidates = labels.filter { $0.name == target }
            guard candidates.count <= 1 else { throw MapRouteError("存在多个同名队伍「\(target)」。") }
            if let row = candidates.first {
                try await game.click(row.location)
                selected = true
                break
            }
            try game.scroll(-4, at: CGPoint(x: 0.23, y: 0.55))
            try await Task.sleep(for: .milliseconds(350))
        }
        guard selected else { throw MapRouteError("队伍列表中找不到「\(target)」。") }
        let (_, confirm) = try await wait(for: \.partyListConfirm, named: "确认所选队伍")
        try await game.click(confirm.location)
        let (_, apply) = try await wait(for: \.partyApply, named: "出战按钮")
        guard try await client.verifyPartyLabel(target) else { throw MapRouteError("出战前未核验到目标队名。") }
        try await game.click(apply.location)
        try await Task.sleep(for: .milliseconds(450))
        try await close()
        let changed = try await world()
        guard changed.scene_id == initial.scene_id else { throw MapRouteError("换队时场景已变化。") }
        let (actual, _) = try await open()
        try await close()
        let final = try await world()
        guard actual == target, final.scene_id == initial.scene_id,
              final.members.map(\.identity) == changed.members.map(\.identity) else {
            throw MapRouteError("出战结果未通过核验，目标「\(target)」，读回「\(actual)」。")
        }
        return actual
    }

    /// 解析原版的 小时:分钟[:跳过动画]，并将超出 24 小时的值折回一天。
    static func parseClock(_ value: String) throws -> (Int, Int, Bool) {
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count), let hour = Int(parts[0]), let minute = Int(parts[1]),
              (-24_000...24_000).contains(hour), (-1440...1440).contains(minute),
              parts.count < 3 || ["true", "false"].contains(parts[2].lowercased()) else {
            throw MapRouteError("时间动作参数须为「小时:分钟」，例如 06:00。")
        }
        let total = ((hour * 60 + minute) % 1440 + 1440) % 1440
        return (total / 60, total % 60, parts.count < 3 || parts[2].lowercased() == "true")
    }

    private func wait(for needle: KeyPath<MapActionInterface, MapScreenPoint?>, named name: String,
                      attempts: Int = 15) async throws -> (CGImage, MapScreenPoint) {
        for _ in 0..<attempts {
            try await Task.sleep(for: .milliseconds(420))
            let frame = try await game.capture()
            let ui = try await worker.recognize(MapActionInterface.self, command: .actionInterface, image: frame)
            if let match = ui[keyPath: needle] { return (frame, match) }
        }
        throw MapRouteError("操作后没有出现「\(name)」。")
    }

    private func clockPoint(radius: Double, minutes: Double, frame: CGImage) -> CGPoint {
        let angle = minutes * .pi / 720
        let scale = min(Double(frame.width) / 1920, 1)
        let x = Double(frame.width) - (1920 - 1441 - radius * cos(angle)) * scale
        let y = Double(frame.height) / 2 + (501.6 - 540 + radius * sin(angle)) * scale
        return CGPoint(x: x / Double(frame.width), y: y / Double(frame.height))
    }

    private func reference(x: Double, y: Double) -> CGPoint {
        CGPoint(x: x / 1920, y: y / 1080)
    }
}
