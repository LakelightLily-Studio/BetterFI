import Carbon.HIToolbox
import Foundation
import CoreGraphics

/// 路线钓鱼流程。先核验钓点和界面，再按原版鱼种、鱼饵与 RodNet 建议抛竿。
@MainActor
final class MapFishingTask {
    private let game: MapGameSession
    private let worker: MapRecognitionWorker
    private let reader = MapTextReader()

    /// 路线沿用自己的状态提示，独立任务显示每个操作阶段。
    private let status: (String) -> Void

    init(game: MapGameSession, worker: MapRecognitionWorker, status: @escaping (String) -> Void = { _ in }) {
        self.status = status
        self.game = game
        self.worker = worker
    }

    /// 路线入口保留原有单轮等待时限。
    func run() async throws {
        try await fishPond(settings: nil)
    }

    /// 任务取消和总超时均等待输入清理结束，之后才允许恢复实时触发。
    func runSolo(_ settings: AutoFishingSettings) async throws {
        let seconds = settings[.whole]
        guard seconds > 0 else { throw MapRouteError("钓鱼任务超时设置为 0 秒，未开始操作。") }
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw MapRouteError("自动钓鱼已达到任务时限（\(seconds) 秒）。")
            }
            group.addTask { try await self.runRounds(settings) }
            defer { group.cancelAll() }
            try await group.next()
        }
    }

    /// 调时前核对当前场景，避免在钓鱼中按 Esc 或在无关页面操作。
    private func runRounds(_ settings: AutoFishingSettings) async throws {
        for hour in settings.policy.hours {
            try Task.checkCancellation()
            if let hour {
                let frame = try await game.capture()
                let ui = try await worker.recognize(MapActionInterface.self, command: .actionInterface, image: frame)
                guard ui.main != nil, try await inspect(frame).exit == nil else {
                    throw MapRouteError("调时需要原神主界面。已进入钓鱼时请选择「不调」。")
                }
                status("正在将游戏时间调至 \(hour):00…")
                try await MapGameActions(game: game, worker: worker).setTime("\(hour):00")
            }
            try await fishPond(settings: settings)
        }
    }

    /// 仅原版方案使用画面中的交互文字，Faritone 由独立原生入口处理。
    private func fishPond(settings: AutoFishingSettings?) async throws {
        status("正在确认钓鱼入口…")
        let initial = try await game.capture()
        status("正在检查钓鱼界面（\(initial.width) × \(initial.height)）…")
        if try await inspect(initial).exit == nil {
            let names = ["钓鱼", "Fishing"]
            status("正在识别画面中的钓鱼提示…")
            guard try await reader.find(names, in: initial,
                                        region: CGRect(x: 0.48, y: 0.22, width: 0.5, height: 0.58), exact: true) != nil else {
                throw MapRouteError("钓鱼点附近没有识别到交互提示。")
            }
            try await game.key(kVK_ANSI_F)
            status("已发送 F，等待游戏响应…")
            try await awaitEntry()
        }

        var selectedBait: String?
        var completed = 0
        for _ in 0..<18 {
            try Task.checkCancellation()
            status("正在识别鱼群和鱼饵…")
            try game.rotate(dx: 0, dy: 260)
            try await Task.sleep(for: .milliseconds(180))
            guard let (bait, current) = try await findBait() else {
                if completed == 0 && (settings?.policy != .all) { throw MapRouteError("未识别到可钓取的鱼群。") }
                status("没有识别到可钓取的鱼群，正在退出钓鱼…")
                try await leavePond()
                return
            }
            if selectedBait != bait {
                status("正在更换鱼饵：\(bait)")
                try await chooseBait(bait, on: current)
                selectedBait = bait
            }
            status("正在瞄准并抛竿…")
            try await cast(using: bait)
            status("正在等待鱼儿上钩…")
            guard try await waitForBite(timeout: settings?[.bite] ?? 25) else {
                guard settings != nil else { throw MapRouteError("等待鱼儿上钩超时。") }
                status("等待上钩超时，正在收竿重新选饵…")
                let state = try await inspect(try await game.capture())
                guard state.exit != nil, let button = state.wait ?? state.lift else {
                    throw MapRouteError("未确认收竿按钮，已停止钓鱼。")
                }
                try await game.click(button.location)
                selectedBait = nil
                try await Task.sleep(for: .seconds(2))
                continue
            }
            status("鱼儿上钩，正在拉条…")
            try await reel()
            completed += 1
            try await Task.sleep(for: .milliseconds(900))
        }
        try await leavePond()
    }

    /// 交互后可能先显示选竿页。只在刚触发钓鱼后的等待窗口中确认一次。
    private func awaitEntry() async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        var confirmed = false
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(300))
            let frame = try await game.capture()
            let state = try await inspect(frame)
            if state.exit != nil { return }
            if !confirmed, let button = state.confirm,
               try await reader.find(["开始钓鱼", "Start Fishing"], in: frame,
                                     region: CGRect(x: 0.35, y: 0, width: 0.65, height: 0.45)) != nil {
                status("正在确认开始钓鱼…")
                try await game.clickMapControl(button.location)
                confirmed = true
            }
        }
        throw MapRouteError(confirmed ? "已点击开始钓鱼，未识别到钓鱼界面。" : "已提交钓鱼交互，10 秒内未识别到开始钓鱼按钮或钓鱼界面。")
    }

    /// 留出镜头移动、收竿动画和鱼群重新出现的时间。
    private func findBait() async throws -> (String, CGImage)? {
        let deadline = ContinuousClock.now + .seconds(10)
        var ready = false
        repeat {
            let frame = try await game.capture()
            if try await inspect(frame).bait != nil {
                ready = true
                let detections = try await worker.recognize(MapFishDetection.self, command: .fish, image: frame)
                let baits = Dictionary(grouping: detections.fish.compactMap(\.bait), by: { $0 })
                if let bait = baits.max(by: { $0.value.count < $1.value.count })?.key { return (bait, frame) }
            }
            try await Task.sleep(for: .milliseconds(300))
        } while ContinuousClock.now < deadline
        guard ready else { throw MapRouteError("已进入钓鱼界面，但未识别到换饵按钮。") }
        return nil
    }

    /// 仅处理钓鱼退出弹窗，回到主界面后才能进入下一轮调时。
    private func leavePond() async throws {
        guard try await inspect(try await game.capture()).exit != nil else {
            throw MapRouteError("未识别到退出钓鱼按钮。")
        }
        try await game.key(kVK_Escape)
        var confirmed = false
        for _ in 0..<15 {
            try await Task.sleep(for: .milliseconds(300))
            let frame = try await game.capture()
            let ui = try await worker.recognize(MapActionInterface.self, command: .actionInterface, image: frame)
            if ui.main != nil { return }
            if !confirmed, let button = ui.confirm,
               try await reader.find(["退出钓鱼", "Stop Fishing", "Quit Fishing"], in: frame,
                                     region: CGRect(x: 0.15, y: 0.2, width: 0.7, height: 0.6)) != nil {
                try await game.clickMapControl(button.location)
                confirmed = true
            }
        }
        throw MapRouteError("未确认退出钓鱼，请检查游戏界面。")
    }

    private func chooseBait(_ name: String, on frame: CGImage) async throws {
        guard try await inspect(frame).bait != nil else { throw MapRouteError("未识别到更换鱼饵按钮。") }
        try await game.rightClick(CGPoint(x: 0.82, y: 0.80))
        try await Task.sleep(for: .milliseconds(500))
        let cards = try await inspect(try await game.capture()).baitCards
        for card in cards.prefix(14) {
            try await game.click(card.location)
            try await Task.sleep(for: .milliseconds(240))
            let detail = try await game.capture()
            if try await reader.find([name], in: detail, region: CGRect(x: 0.26, y: 0.21, width: 0.71, height: 0.72)) != nil,
               let confirmation = try await inspect(detail).confirm {
                try await game.click(confirmation.location)
                try await Task.sleep(for: .milliseconds(480))
                return
            }
        }
        throw MapRouteError("换饵界面中没有识别到「\(name)」。")
    }

    private func cast(using bait: String) async throws {
        _ = try await game.capture()
        try await game.withFishingMouse { hold in
            try hold(true)
            try await Task.sleep(for: .milliseconds(420))
            for index in 0..<18 {
                let screenshot = try await game.capture()
                let targets = try await worker.recognize(MapFishDetection.self, command: .fish, image: screenshot)
                let best = targets.fish.filter { $0.bait == bait && $0.aim != nil }
                    .min { first, second in hypot(first.aim!.dx, first.aim!.dy) < hypot(second.aim!.dx, second.aim!.dy) }
                if let aim = best?.aim, aim.state >= 0 {
                    if aim.state == 0 { return }
                    try game.rotate(dx: Int(aim.dx.rounded()), dy: Int(aim.dy.rounded()))
                } else {
                    try game.rotate(dx: index.isMultiple(of: 2) ? 42 : -24, dy: targets.hasRod ? 0 : 46)
                }
                try await Task.sleep(for: .milliseconds(110))
            }
            throw MapRouteError("扬竿后无法把鱼饵落点调整到目标鱼附近。")
        }
    }

    private func waitForBite(timeout: Int) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(timeout)
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(280))
            let frame = try await game.capture()
            let state = try await inspect(frame)
            guard state.exit != nil else { throw MapRouteError("抛竿后退出了钓鱼界面。") }
            if let lift = state.lift, state.wait == nil {
                try await game.click(lift.location)
                return true
            }
            if let lift = state.lift, try await reader.find(["鱼儿上钩", "上钩", "You've got a bite"], in: frame,
                region: CGRect(x: 0.20, y: 0.57, width: 0.60, height: 0.36)) != nil {
                try await game.click(lift.location)
                return true
            }
        }
        return false
    }

    private func reel() async throws {
        _ = try await game.capture()
        try await game.withFishingMouse { hold in
            let deadline = ContinuousClock.now + .seconds(28)
            var lastSeen: ContinuousClock.Instant?
            while ContinuousClock.now < deadline {
                let info = try await inspect(try await game.capture())
                if let direction = info.reel {
                    lastSeen = .now
                    try hold(direction)
                } else {
                    try hold(false)
                    if let lastSeen, ContinuousClock.now - lastSeen > .seconds(1) { return }
                }
                try await Task.sleep(for: .milliseconds(55))
            }
            throw MapRouteError("无法完成钓鱼拉条。")
        }
    }

    private func inspect(_ frame: CGImage) async throws -> MapFishingInterface {
        try await worker.recognize(MapFishingInterface.self, command: .fishingInterface, image: frame)
    }
}
