import Carbon.HIToolbox
import CoreGraphics

/// 战斗结束后扫描世界模型中的掉落物，并复用 BetterFI 的拾取规则。
@MainActor
struct CombatLootTask {
    struct Options: Sendable {
        var scan = true
        var scanLength: Duration = .seconds(15)
        var gather = true
        var secondGather = false
        var needEliteExperience = false
        var pickupParty = ""
        var threshold = 0
        var eliteOnly = EliteOnly.closed
    }

    enum EliteOnly: String, Sendable {
        case closed = "Closed"
        case allowRealtimePick = "AllowAutoPickupForNonElite"
        case noPickup = "DisableAutoPickupForNonElite"
    }

    struct Detection: Decodable, Sendable {
        let label: String
        let confidence: Double
        let x: Double
        let y: Double
        let width: Double
        let height: Double

        var center: CGPoint { CGPoint(x: x + width / 2, y: y + height / 2) }
        var lowerEdge: Double { y + height }
    }

    let game: MapGameSession
    let worker: MapRecognitionWorker
    let pick: (CGImage) async throws -> Bool

    func scan(for length: Duration) async throws {
        guard length > .zero else { return }
        let deadline = ContinuousClock.now + length
        var emptyFrames = 0
        while .now < deadline {
            let frame = try await game.capture()
            if try await pick(frame) {
                try await Task.sleep(for: .milliseconds(130))
                continue
            }
            let state = try await worker.recognize([Detection].self, command: .combatWorld, image: frame)
            guard .now < deadline else { return }
            try game.checkCombatInput()
            let items = state.filter { $0.label == "drops" || $0.label == "ore" }
            if let closest = items.min(by: { distance(to: $0) < distance(to: $1) }) {
                emptyFrames = 0
                var keys: [Int] = []
                if closest.center.x < 880 / 1920.0 { keys.append(kVK_ANSI_A) }
                if closest.center.x > 1040 / 1920.0 { keys.append(kVK_ANSI_D) }
                if closest.lowerEdge < 770 / 1080.0 { keys.append(kVK_ANSI_W) }
                if closest.lowerEdge > 900 / 1080.0 { keys.append(kVK_ANSI_S) }
                if !keys.isEmpty { try await game.keys(keys, .milliseconds(175)) }
            } else {
                let dropView = emptyFrames.isMultiple(of: 10) ? 65 : 0
                try game.rotate(dx: 65, dy: dropView)
                emptyFrames += 1
            }
            try await Task.sleep(for: .milliseconds(170))
        }
    }

    private func distance(to item: Detection) -> Double {
        let x = (item.center.x - 0.5) * 1920
        let y = (item.lowerEdge - 888.88 / 1080) * 1080
        return x * x + 14 * y * y
    }
}
