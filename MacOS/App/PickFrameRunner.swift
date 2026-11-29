import Foundation

/// 每张稳定且命中的画面最多交互一次，发送前再次检查取消和前台状态。
@MainActor
enum PickFrameRunner {
    /// 给仍在淡入的名称留出新帧，对持续读不出的同一提示保留后备识别。
    struct NameFallback {
        private var candidate: (x: Int, y: Int, since: ContinuousClock.Instant)?
        private var lastAttempt: ContinuousClock.Instant?

        mutating func shouldRecognize(_ prompt: PickPrompt, at displayedAt: ContinuousClock.Instant) -> Bool {
            if let candidate, abs(candidate.x - prompt.x) <= 2, abs(candidate.y - prompt.y) <= 2 {
                if prompt.nameHasVisibleText == false, displayedAt - candidate.since < .milliseconds(50) {
                    return false
                }
            } else {
                candidate = (prompt.x, prompt.y, displayedAt)
                lastAttempt = nil
                if prompt.nameHasVisibleText == false { return false }
            }
            if let lastAttempt, displayedAt - lastAttempt < .milliseconds(80) { return false }
            lastAttempt = displayedAt
            return true
        }

        /// 镜头一直移动时，保留用最新画面补判未知名称的机会。
        func shouldWaitForCurrentResult(_ prompt: PickPrompt, at displayedAt: ContinuousClock.Instant) -> Bool {
            guard let candidate, lastAttempt != nil,
                  abs(candidate.x - prompt.x) <= 2, abs(candidate.y - prompt.y) <= 2 else { return false }
            return displayedAt - candidate.since >= .milliseconds(150)
        }
    }

    /// 为相邻帧复核留出时间，并限制移动背景造成的等待。
    static func transitionWaitExpired(_ age: Duration?) -> Bool {
        age.map { $0 >= .milliseconds(50) } ?? false
    }

    static func run(prompt: PickPrompt, transitionAge: Duration? = nil,
                    isForeground: () -> Bool,
                    send: () async throws -> Void) async throws -> Bool {
        try Task.checkCancellation()
        guard prompt.detected, !prompt.isLKeyPresent,
              !prompt.isTransitioning || transitionWaitExpired(transitionAge),
              isForeground() else { return false }
        try await send()
        return true
    }
}
