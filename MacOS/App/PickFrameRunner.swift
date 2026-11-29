import Foundation

/// 每张稳定且命中的画面最多交互一次，发送前再次检查取消和前台状态。
@MainActor
enum PickFrameRunner {
    /// 识别进程已用相邻帧差分排除静止背景；动态背景最多只阻断 100 ms。
    static func isSettling(_ prompt: PickPrompt, sinceLastInput: Duration?,
                           transitionAge: Duration?) -> Bool {
        guard prompt.isTransitioning else { return false }
        return transitionAge.map { $0 < .milliseconds(100) } ?? true
    }

    static func run(prompt: PickPrompt, sinceLastInput: Duration? = nil, transitionAge: Duration? = nil,
                    isForeground: () -> Bool,
                    send: () async throws -> Void) async throws -> Bool {
        try Task.checkCancellation()
        guard prompt.detected, !isSettling(prompt, sinceLastInput: sinceLastInput, transitionAge: transitionAge),
              isForeground() else { return false }
        try await send()
        return true
    }
}
