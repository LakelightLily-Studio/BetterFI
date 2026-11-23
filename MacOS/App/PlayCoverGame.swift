import AppKit
import CoreGraphics
@preconcurrency import ScreenCaptureKit

/// 通过系统接口定位游戏、截取独立窗口和投递一次前台按键。
@MainActor
enum PlayCoverGame {
    /// 窗口切换或最小化时，调用方可在下一轮重新尝试截图。
    struct CaptureUnavailable: LocalizedError {
        var errorDescription: String? {
            "暂时找不到可截图的原神窗口。请还原游戏窗口并切到它所在的桌面空间。"
        }
    }

    static var running: NSRunningApplication? {
        for identifier in ["com.miHoYo.Yuanshen", "com.miHoYo.GenshinImpact"] {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: identifier).first {
                return app
            }
        }
        return nil
    }

    /// 在用户发起交互时请求一次前台切换，失焦恢复由用户切回游戏。
    static func requestForeground(_ app: NSRunningApplication) {
        guard NSApp.isActive, !app.isTerminated, !isForeground(app) else { return }
        app.unhide()
        NSApp.yieldActivation(to: app)
        app.activate(from: .current, options: [.activateAllWindows])
    }

    static func waitForForeground(_ app: NSRunningApplication) async throws {
        requestForeground(app)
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

    static func capture(processID: pid_t) async throws -> CGImage {
        guard CGPreflightScreenCaptureAccess() else { throw failure("缺少屏幕录制授权，无法截取游戏窗口。") }

        do {
            guard let capture = try await findWindow(processID: processID) else { throw CaptureUnavailable() }

            let config = SCStreamConfiguration()
            config.width = Int(capture.width.rounded())
            config.height = Int(capture.height.rounded())
            config.ignoreShadowsSingleWindow = true
            config.showsCursor = false
            return try await SCScreenshotManager.captureImage(contentFilter: capture.filter, configuration: config)
        } catch let error as SCStreamError where [.noWindowList, .noDisplayList, .noCaptureSource,
                                                   .failedApplicationConnectionInterrupted].contains(error.code) {
            throw CaptureUnavailable()
        }
    }

    /// 优先选择当前桌面的游戏主窗口，其次选择尺寸符合要求的同进程窗口。
    static func findWindow(processID: pid_t) async throws
        -> (filter: SCContentFilter, width: CGFloat, height: CGFloat, windowID: CGWindowID)? {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let windows = content.windows.filter {
            $0.owningApplication?.processID == processID && $0.windowLayer == 0 && $0.isOnScreen
        }
        let candidates = windows.compactMap { window
            -> (filter: SCContentFilter, width: CGFloat, height: CGFloat, windowID: CGWindowID, hasGameTitle: Bool)? in
            let title = window.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let hasGameTitle = title == "原神" || title.localizedCaseInsensitiveCompare("Genshin Impact") == .orderedSame

            // Retina 窗口的逻辑尺寸可能很小，按实际捕获像素过滤工具窗口。
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let width = filter.contentRect.width * CGFloat(filter.pointPixelScale)
            let height = filter.contentRect.height * CGFloat(filter.pointPixelScale)
            guard width.isFinite, height.isFinite, width >= 800, height >= 450,
                  (1.25...3.6).contains(width / height) else { return nil }
            return (filter, width, height, window.windowID, hasGameTitle)
        }
        guard let window = candidates.max(by: {
            if $0.hasGameTitle != $1.hasGameTitle { return $1.hasGameTitle }
            return $0.width * $0.height < $1.width * $1.height
        }) else {
            return nil
        }
        return (window.filter, window.width, window.height, window.windowID)
    }

    static func tap(_ key: Int, in app: NSRunningApplication, holdDuration: Duration = .milliseconds(10)) async throws {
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
