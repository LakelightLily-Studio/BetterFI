import Foundation

/// 每张稳定且命中的画面最多交互一次，发送前再次检查取消和前台状态。
@MainActor
enum PickFrameRunner {
    /// 单帧梯度只能提示列表可能正在过渡，在实际交互后的短时间内才据此等待。
    static func isSettling(_ prompt: PickPrompt, sinceLastInput: Duration?) -> Bool {
        prompt.isTransitioning && (sinceLastInput.map { $0 < .milliseconds(250) } ?? false)
    }

    static func run(prompt: PickPrompt, sinceLastInput: Duration? = nil, isForeground: () -> Bool,
                    send: () async throws -> Void) async throws -> Bool {
        try Task.checkCancellation()
        guard prompt.detected, !isSettling(prompt, sinceLastInput: sinceLastInput), isForeground() else { return false }
        try await send()
        return true
    }
}
