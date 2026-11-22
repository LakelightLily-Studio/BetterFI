import AppKit
import CoreGraphics
import ScreenCaptureKit

/// 通过系统接口定位游戏、截取独立窗口和投递一次前台按键。
@MainActor
enum PlayCoverGame {
    static var running: NSRunningApplication? {
        for identifier in ["com.miHoYo.Yuanshen", "com.miHoYo.GenshinImpact"] {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: identifier).first {
                return app
            }
        }
        return nil
    }

    static func activate(_ app: NSRunningApplication) async throws {
        NSApp.yieldActivation(to: app)
        app.activate()
        for _ in 0..<20 {
            try Task.checkCancellation()
            if app.isActive {
                try await Task.sleep(for: .milliseconds(250))
                if app.isActive { return }
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw failure("未能切到原神，请检查游戏窗口是否已打开。")
    }

    nonisolated static func capture(processID: pid_t) async throws -> CGImage {
        let shareable = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let windows = shareable.windows.filter {
            $0.owningApplication?.processID == processID && $0.isOnScreen && $0.windowLayer == 0 &&
                $0.frame.width >= 400 && $0.frame.height >= 225
        }
        guard let window = windows.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else {
            throw failure("找不到游戏窗口。请还原游戏窗口并切到它所在的桌面空间。")
        }

        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let width = filter.contentRect.width * CGFloat(filter.pointPixelScale)
        let height = filter.contentRect.height * CGFloat(filter.pointPixelScale)
        guard width.isFinite, height.isFinite, width > 0, height > 0 else {
            throw failure("游戏窗口没有有效的捕获尺寸。")
        }
        config.width = Int(width.rounded())
        config.height = Int(height.rounded())
        config.ignoreShadowsSingleWindow = true
        config.showsCursor = false
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    static func tap(_ key: Int, in app: NSRunningApplication) async throws {
        try Task.checkCancellation()
        guard CGPreflightPostEventAccess() else { throw failure("缺少辅助功能授权，已取消发送按键。") }
        guard app.isActive, !app.isTerminated else { throw failure("游戏已失焦，已取消发送按键。") }
        let source = CGEventSource(stateID: .privateState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: false) else {
            throw failure("系统无法创建键盘事件。")
        }

        let processID = app.processIdentifier
        down.post(tap: .cghidEventTap)
        defer {
            if app.isActive { up.post(tap: .cghidEventTap) }
            else if !app.isTerminated { up.postToPid(processID) }
        }
        try await Task.sleep(for: .milliseconds(120))
    }

    nonisolated static func failure(_ message: String) -> NSError {
        NSError(domain: "io.bettergi.mac.prototype", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
