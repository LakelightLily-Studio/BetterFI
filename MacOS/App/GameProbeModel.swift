import AppKit
import Carbon.HIToolbox
import Observation

/// 管理截图预览与两项一次性操作，操作结束后恢复到可再次运行的状态。
@MainActor
@Observable
final class GameProbeModel {
    private(set) var status = "正在检查连接…"
    private(set) var frame: CGImage?
    private(set) var hasGame = false
    private var operation: Task<Void, Never>?
    var isBusy: Bool { operation != nil }

    func refreshPermissions() {
        hasGame = PlayCoverGame.running != nil
        let captureStatus = CGPreflightScreenCaptureAccess() ? "已授权" : "待授权"
        let inputStatus = CGPreflightPostEventAccess() ? "已授权" : "待授权"
        status = "屏幕录制\(captureStatus) · 辅助功能\(inputStatus)"
    }

    func cancel() {
        operation?.cancel()
    }

    func capturePreview() {
        run { app in
            try self.requireScreenAccess()
            let frame = try await PlayCoverGame.capture(processID: app.processIdentifier)
            try Task.checkCancellation()
            self.frame = frame
            self.status = "已截取 \(frame.width) × \(frame.height) 画面。"
        }
    }

    func testMapKey() {
        run { app in
            try self.requireInputAccess()
            try await self.prepareInput(in: app)
            try await PlayCoverGame.tap(kVK_ANSI_M, in: app)
            self.status = "已向游戏发送 M。请确认地图是否打开或关闭。"
        }
    }

    func inspectPrompt() {
        run { app in
            try self.requireScreenAccess()
            let match = try await self.capturePrompt(in: app)
            let score = match.score.formatted(.percent.precision(.fractionLength(0)))
            self.status = match.detected ? "识别到 F 提示（匹配度 \(score)）。" : "未识别到 F 提示（最高匹配度 \(score)）。"
        }
    }

    func pickOnce() {
        run { app in
            try self.requireScreenAccess()
            try self.requireInputAccess()
            try await self.prepareInput(in: app)
            let match = try await self.capturePrompt(in: app)
            guard match.detected else {
                self.status = "未发现 F 提示（最高匹配度 \(match.score.formatted(.percent.precision(.fractionLength(0))))）。"
                return
            }

            try await PlayCoverGame.tap(kVK_ANSI_F, in: app)
            self.status = "已发送 F，正在复查提示…"
            try await Task.sleep(for: .milliseconds(250))
            let remaining = try await self.capturePrompt(in: app)
            self.status = remaining.detected ? "已发送 F，画面仍有 F 提示。" : "已发送 F，当前画面未再识别到 F 提示。"
        }
    }

    private func prepareInput(in app: NSRunningApplication) async throws {
        status = "等待原神切到前台。如果没有自动切换，请在 10 秒内点一下游戏窗口。"
        try await PlayCoverGame.waitForForeground(app)
    }

    private func capturePrompt(in app: NSRunningApplication) async throws -> PickPrompt {
        let image = try await PlayCoverGame.capture(processID: app.processIdentifier)
        try Task.checkCancellation()
        frame = image
        let match = try await PickPrompt.detect(in: image)
        try Task.checkCancellation()
        return match
    }

    private func run(_ action: @escaping @MainActor (NSRunningApplication) async throws -> Void) {
        guard operation == nil else { return }
        guard let app = PlayCoverGame.running else {
            hasGame = false
            status = "请先用 PlayCover 启动原神，再试一次。"
            return
        }
        hasGame = true
        status = "正在处理…"
        operation = Task {
            defer { operation = nil }
            do {
                try await action(app)
            } catch is CancellationError {
                status = "操作已取消。"
            } catch {
                status = error.localizedDescription
            }
        }
    }

    private func requireScreenAccess() throws {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            throw PlayCoverGame.failure("请在「隐私与安全性 → 屏幕录制」授权 BetterGI Mac，重新打开后再试。")
        }
    }

    private func requireInputAccess() throws {
        guard CGPreflightPostEventAccess() || CGRequestPostEventAccess() else {
            throw PlayCoverGame.failure("请在「隐私与安全性 → 辅助功能」授权 BetterGI Mac，再试一次。")
        }
    }
}
