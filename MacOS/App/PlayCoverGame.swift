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

    static func waitForForeground(_ app: NSRunningApplication) async throws {
        if NSApp.isActive && !isForeground(app) {
            app.unhide()
            NSApp.yieldActivation(to: app)
            app.activate(from: .current, options: [.activateAllWindows])
        }

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(10)
        while clock.now < deadline && !app.isTerminated {
            try Task.checkCancellation()
            if isForeground(app) {
                try await Task.sleep(for: .milliseconds(250))
                if isForeground(app) { return }
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw failure("未检测到原神处于前台。请重试，并在 10 秒内点一下游戏窗口。")
    }

    static func isForeground(_ app: NSRunningApplication) -> Bool {
        !app.isTerminated && NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
    }

    nonisolated static func capture(processID: pid_t) async throws -> CGImage {
        var window = try await findWindow(processID: processID, onScreenOnly: true)
        if window == nil {
            if let app = NSRunningApplication(processIdentifier: processID) {
                app.unhide()
                app.activate(options: [.activateAllWindows])
                try await Task.sleep(for: .milliseconds(500))
            }
            window = try await findWindow(processID: processID, onScreenOnly: true)
        }
        if window == nil {
            window = try await findWindow(processID: processID, onScreenOnly: false)
        }
        guard let window else {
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

    /// 优先选择当前屏幕上的原始游戏窗口，找不到时再接受其他桌面空间的窗口。
    nonisolated private static func findWindow(processID: pid_t, onScreenOnly: Bool) async throws -> SCWindow? {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: onScreenOnly)
        let candidates = content.windows.filter {
            $0.owningApplication?.processID == processID && $0.windowLayer == 0 &&
                $0.frame.width >= 800 && $0.frame.height >= 450
        }
        let titled = candidates.filter { $0.title?.contains("原神") == true }
        return (titled.isEmpty ? candidates : titled).max {
            $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height
        }
    }

    static func tap(_ key: Int, in app: NSRunningApplication, holdDuration: Duration = .milliseconds(120)) async throws {
        try Task.checkCancellation()
        guard CGPreflightPostEventAccess() else { throw failure("缺少辅助功能授权，已取消发送按键。") }
        guard let source = CGEventSource(stateID: .combinedSessionState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: false) else {
            throw failure("系统无法创建键盘事件。")
        }

        guard isForeground(app) else { throw failure("游戏已失焦，已取消发送按键。") }
        down.flags = []
        up.flags = []
        down.post(tap: .cghidEventTap)
        defer {
            if isForeground(app) { up.post(tap: .cghidEventTap) }
            else if !app.isTerminated { up.postToPid(app.processIdentifier) }
        }
        try await Task.sleep(for: holdDuration)
    }

    nonisolated static func failure(_ message: String) -> NSError {
        NSError(domain: "io.bettergi.mac.prototype", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
