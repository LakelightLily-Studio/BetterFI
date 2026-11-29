import Foundation

/// 每张稳定且命中的画面最多交互一次，发送前再次检查取消和前台状态。
@MainActor
enum PickFrameRunner {
    /// 单帧梯度可能是真实列表过渡，也可能是明亮静止背景的误判。
    /// 首次发现过渡时短暂等待稳定；持续过久则视为误判，避免永久阻止拾取。
    static func isSettling(_ prompt: PickPrompt, sinceLastInput: Duration?, transitionAge: Duration?) -> Bool {
        guard prompt.isTransitioning else { return false }
        if let sinceLastInput, sinceLastInput < .milliseconds(250) { return true }
        return transitionAge.map { $0 < .milliseconds(500) } ?? true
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
