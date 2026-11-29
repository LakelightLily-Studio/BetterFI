import Foundation

/// 每张稳定且命中的画面最多交互一次，发送前再次检查取消和前台状态。
@MainActor
enum PickFrameRunner {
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
