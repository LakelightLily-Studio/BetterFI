import Carbon.HIToolbox
import Foundation
import CoreGraphics

/// 路线钓鱼流程。先核验钓点和界面，再按原版鱼种、鱼饵与 RodNet 建议抛竿。
@MainActor
final class MapFishingTask {
    private let game: MapGameSession
    private let worker: MapRecognitionWorker
    private let reader = MapTextReader()

    init(game: MapGameSession, worker: MapRecognitionWorker) {
        self.game = game
        self.worker = worker
    }

    func run() async throws {
        let initial = try await game.capture()
        if try await inspect(initial).exit == nil {
            let names = ["钓鱼", "Fishing"]
            let queued = try await game.withFaritone(["gathering.get_state", "gathering.execute"]) { client in
                try await client.interactWithOption(named: Set(names)) { [game] in try game.checkRouteInput() }
            }
            if queued != true {
                let frame = if game.nativeAvatars { try await game.capture() } else { initial }
                guard try await reader.find(names, in: frame,
                                            region: CGRect(x: 0.48, y: 0.22, width: 0.5, height: 0.58)) != nil else {
                    throw MapRouteError("钓鱼点附近没有识别到交互提示。")
                }
                try await game.key(kVK_ANSI_F)
            }
            try await Task.sleep(for: .milliseconds(900))
        }
        var current = try await game.capture()
        guard try await inspect(current).exit != nil else { throw MapRouteError("未能进入钓鱼界面。") }

        var selectedBait: String?
        var completed = 0
        for _ in 0..<18 {
            try Task.checkCancellation()
            try game.rotate(dx: 0, dy: 260)
            try await Task.sleep(for: .milliseconds(180))
            current = try await game.capture()
            let detections = try await worker.recognize(MapFishDetection.self, command: .fish, image: current)
            let baits = Dictionary(grouping: detections.fish.compactMap(\.bait), by: { $0 })
            guard let bait = baits.max(by: { $0.value.count < $1.value.count })?.key else {
                if completed == 0 { throw MapRouteError("未识别到可钓取的鱼群。") }
                try await game.key(kVK_Escape)
                return
            }
            if selectedBait != bait {
                try await chooseBait(bait, on: current)
                selectedBait = bait
            }
            try await cast(using: bait)
            try await waitForBite()
            try await reel()
            completed += 1
            try await Task.sleep(for: .milliseconds(900))
        }
        try await game.key(kVK_Escape)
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

    private func waitForBite() async throws {
        let deadline = ContinuousClock.now + .seconds(25)
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(280))
            let frame = try await game.capture()
            let state = try await inspect(frame)
            guard state.exit != nil else { throw MapRouteError("抛竿后退出了钓鱼界面。") }
            if let lift = state.lift, state.wait == nil {
                try await game.click(lift.location)
                return
            }
            if let lift = state.lift, try await reader.find(["鱼儿上钩", "上钩", "You've got a bite"], in: frame,
                region: CGRect(x: 0.20, y: 0.57, width: 0.60, height: 0.36)) != nil {
                try await game.click(lift.location)
                return
            }
        }
        throw MapRouteError("等待鱼儿上钩超时。")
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
