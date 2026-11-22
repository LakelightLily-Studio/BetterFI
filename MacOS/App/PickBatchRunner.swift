import Foundation

/// 根据本帧可见提示和批次上限发送交互，失焦或取消后放弃剩余次数。
@MainActor
enum PickBatchRunner {
    static func run(visibleCount: Int, limit: Int, isForeground: () -> Bool,
                    send: () async throws -> Void) async throws -> Int {
        let count = min(max(visibleCount, 0), min(max(limit, 1), 8))
        var sent = 0
        for index in 0..<count {
            try Task.checkCancellation()
            guard isForeground() else { break }
            try await send()
            sent += 1
            if index + 1 < count {
                try await Task.sleep(for: .milliseconds(60))
            }
        }
        return sent
    }
}
