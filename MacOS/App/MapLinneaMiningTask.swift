import Carbon.HIToolbox
import CoreGraphics

/// 莉奈娅用瞄准模式查找矿石，准星进入模型识别框后才射击。
@MainActor
struct MapLinneaMiningTask {
    let game: MapGameSession
    let worker: MapRecognitionWorker

    private struct Ore: Decodable, Sendable {
        let x: Double
        let y: Double
        let width: Double
        let height: Double

        var offsetX: Double { x + width / 2 - 0.5 }
        var offsetY: Double { y + height / 2 - 0.5 }
        var distance: Double { hypot(offsetX, offsetY) }

        var isCentered: Bool {
            abs(offsetX) <= width / 2 + 3.0 / 1920 && abs(offsetY) <= height / 2 + 3.0 / 1080
        }
    }

    func run(shots: Int, rounds: Int) async throws {
        try await game.key(kVK_ANSI_R)
        do {
            try await Task.sleep(for: .milliseconds(400))
            try await mine(shots: shots, rounds: rounds)
        } catch {
            // 退出瞄准属于清理，只在原神仍处于前台时发送。
            await Task { try? await game.key(kVK_ANSI_R) }.value
            throw error
        }
        try await game.key(kVK_ANSI_R)
    }

    private func mine(shots: Int, rounds: Int) async throws {
        var completed = 0
        for round in 0..<rounds {
            if try await alignWithOre() {
                try await Task.sleep(for: .milliseconds(300))
                try game.checkCombatInput()
                try await game.attack()
                try await Task.sleep(for: .seconds(2))
                completed += 1
                if completed == shots { return }
            } else if round + 1 < rounds {
                try game.checkCombatInput()
                try game.rotate(dx: -250)
                try await Task.sleep(for: .milliseconds(800))
            }
        }
        if completed == 0 { throw MapRouteError("莉奈娅挖矿未找到可瞄准的矿石。") }
    }

    private func alignWithOre() async throws -> Bool {
        _ = try await game.capture()
        let release = try game.beginCombatInput(.mouse(2))
        defer { game.release(release) }
        try await Task.sleep(for: .milliseconds(1500))
        for attempt in 0..<7 {
            let frame = try await game.capture()
            let ores = try await worker.recognize([Ore].self, command: .routeOre, image: frame)
            guard let nearest = ores.min(by: { $0.distance < $1.distance }) else { return false }
            if nearest.isCentered { return true }
            if attempt == 6 { break }
            try game.checkCombatInput()
            let dx = Int((nearest.offsetX * 1920 * 0.45).rounded())
            let dy = Int((nearest.offsetY * 1080 * 0.80).rounded())
            try game.rotate(dx: dx, dy: dy)
            try await Task.sleep(for: .milliseconds(150))
        }
        return false
    }
}
