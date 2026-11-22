import Foundation

/// 每张稳定且命中的画面最多交互一次，发送前再次检查取消和前台状态。
@MainActor
enum PickFrameRunner {
    static func run(prompt: PickPrompt, isForeground: () -> Bool,
                    send: () async throws -> Void) async throws -> Bool {
        try Task.checkCancellation()
        guard prompt.detected, !prompt.isTransitioning, isForeground() else { return false }
        try await send()
        return true
    }
}
