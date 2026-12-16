import Foundation

/// 从识别进程返回的战技图标，只有本次截图的出战槽位和角色一致时才可以使用。
struct CombatComboSkillIcon: Decodable, Sendable {
    let slot: Int
    let avatar: String
    let code: String
    let cooldown: Bool
    let bounds: CombatDetectionOverlay.Region

    func belongs(to name: String, in slot: Int) -> Bool {
        self.slot == slot && avatar.caseInsensitiveCompare(name) == .orderedSame
    }

    func isReady(allowVariant: Bool) -> Bool { !cooldown && (code == "01" || allowVariant) }
}

/// 连招的三态 CD 记录。释放后未读出冷却数字时保留未知，切到场上角色后再用图标确认。
struct CombatComboSkillCooldown {
    enum State { case ready, cooldown, unknown }

    private var lastUse: ContinuousClock.Instant?
    private var readyAt: ContinuousClock.Instant?

    mutating func recordUse(at instant: ContinuousClock.Instant) {
        lastUse = instant
        readyAt = nil
    }

    mutating func confirmOriginalReady(at instant: ContinuousClock.Instant) {
        readyAt = instant
    }

    mutating func confirmCooldown(_ seconds: Double, observedAt instant: ContinuousClock.Instant) {
        readyAt = instant + .seconds(seconds)
    }

    func state(at instant: ContinuousClock.Instant, manual: Double?) -> State {
        if let manual, manual > 0 {
            return lastUse.map { instant < $0 + .seconds(manual) ? .cooldown : .ready } ?? .ready
        }
        if let readyAt { return instant < readyAt ? .cooldown : .ready }
        return lastUse == nil ? .ready : .unknown
    }
}

/// 与原版爆发流程一致，最多重试十次。离开就绪状态后等待动画，停止发送按键。
@MainActor
func retryBurstWhileReady(pauseAfterCast: Duration, press: () async throws -> Void,
                          observe: () async throws -> Bool, wait: (Duration) async throws -> Void) async throws {
    for _ in 0..<10 {
        try Task.checkCancellation()
        try await press()
        try await wait(.milliseconds(200))
        if try await observe() == false {
            try await wait(pauseAfterCast)
            return
        }
    }
}
