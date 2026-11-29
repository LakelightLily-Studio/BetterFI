import AppKit
import Carbon.HIToolbox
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

    /// 全屏切换时截图接口可能暂时没有可用的窗口或显示器。
    nonisolated static func isTransientCaptureError(_ error: SCStreamError) -> Bool {
        [.noWindowList, .noDisplayList, .noCaptureSource, .failedApplicationConnectionInterrupted].contains(error.code)
    }

    nonisolated static let syntheticInputTag: Int64 = 0x4246_495F_494E_5054
    static let gameBundleIDs = ["com.miHoYo.Yuanshen", "com.miHoYo.GenshinImpact"]

    /// 窗口列表和截图器共享的精确目标。同一应用的不同窗口各有独立 ID。
    struct WindowTarget: Identifiable {
        let id: CGWindowID
        let processID: pid_t
        let title: String
        let applicationName: String
        let isGame: Bool

        @MainActor fileprivate init(window: SCWindow, owner: SCRunningApplication) {
            id = window.windowID
            processID = owner.processID
            title = window.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            applicationName = owner.applicationName
            isGame = PlayCoverGame.gameBundleIDs.contains(owner.bundleIdentifier)
        }
    }

    /// ScreenCaptureKit 为单个窗口给出的捕获过滤器和实际像素尺寸。
    struct WindowSource {
        let filter: SCContentFilter
        let width: CGFloat
        let height: CGFloat
        let target: WindowTarget
        private let configuration: SCStreamConfiguration
        var windowID: CGWindowID { target.id }

        @MainActor fileprivate init(window: SCWindow, owner: SCRunningApplication) {
            let filter = SCContentFilter(desktopIndependentWindow: window)
            self.filter = filter
            width = filter.contentRect.width * CGFloat(filter.pointPixelScale)
            height = filter.contentRect.height * CGFloat(filter.pointPixelScale)
            target = WindowTarget(window: window, owner: owner)
            let config = SCStreamConfiguration()
            config.width = Int(width.rounded())
            config.height = Int(height.rounded())
            config.ignoreShadowsSingleWindow = true
            config.showsCursor = false
            configuration = config
        }

        /// 复用尺寸与过滤配置捕获原始像素，隐藏鼠标指针与系统窗影。
        @MainActor func screenshot() async throws -> CGImage {
            try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        }
    }

    static var running: NSRunningApplication? {
        for identifier in gameBundleIDs {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: identifier).first(where: { !$0.isTerminated }) {
                return app
            }
        }
        return nil
    }

    /// 通过 Launch Services 启动用户选择的 .app，并等待应用完成注册。
    static func launch(at url: URL) async throws {
        guard url.pathExtension.lowercased() == "app",
              FileManager.default.fileExists(atPath: url.path) else {
            throw failure("所选原神应用已不可用，请重新选择 .app 文件。")
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
    }

    /// 应用启动后由 Launch Services 异步注册进程，因此轮询等待原神可用。
    static func waitForRunning(timeout: Duration = .seconds(30)) async throws -> NSRunningApplication {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            try Task.checkCancellation()
            if let app = running { return app }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw failure("启动原神失败或等待超时。请确认所选 .app 能够正常启动。")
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

    /// 只读物理方向键状态，避免截图会话切换中断用户正在进行的移动。
    static var movementKeyIsHeld: Bool {
        [kVK_ANSI_W, kVK_ANSI_A, kVK_ANSI_S, kVK_ANSI_D].contains {
            CGEventSource.keyState(.hidSystemState, key: CGKeyCode($0))
        }
    }

    /// 选窗时主动申请屏幕录制权限，与启动截图器使用相同的权限提示。
    static func requireScreenAccess() throws {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            throw failure("请在「隐私与安全性 → 屏幕录制」授权 BetterFI，重新打开后再试。")
        }
    }

    /// 只列当前桌面上的应用窗口，原神排在前面。
    static func availableWindows() async throws -> [WindowTarget] {
        try requireScreenAccess()
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        return content.windows.compactMap { window -> WindowTarget? in
            guard let owner = window.owningApplication, owner.processID != ProcessInfo.processInfo.processIdentifier,
                  window.windowLayer == 0, window.isOnScreen, !window.frame.isEmpty else { return nil }
            let target = WindowTarget(window: window, owner: owner)
            return target.title.isEmpty && !target.isGame ? nil : target
        }.sorted {
            if $0.isGame != $1.isGame { return $0.isGame }
            return $0.id > $1.id
        }
    }

    static func capture(processID: pid_t, windowID: CGWindowID? = nil) async throws -> CGImage {
        guard CGPreflightScreenCaptureAccess() else { throw failure("缺少屏幕录制授权，无法截取游戏窗口。") }

        do {
            guard let source = try await findWindow(processID: processID, windowID: windowID) else {
                throw CaptureUnavailable()
            }
            try Task.checkCancellation()
            return try await capture(source: source)
        } catch let error as SCStreamError where isTransientCaptureError(error) {
            throw CaptureUnavailable()
        }
    }

    /// 复用已解析的窗口过滤器，避免自动拾取每帧重新枚举全系统窗口。
    static func capture(source: WindowSource) async throws -> CGImage {
        do {
            return try await source.screenshot()
        } catch let error as SCStreamError where isTransientCaptureError(error) {
            throw CaptureUnavailable()
        }
    }

    /// 严格按 ID 选窗时允许任意尺寸；优先 ID 仅在它符合游戏尺寸时采用。
    static func findWindow(processID: pid_t, windowID: CGWindowID? = nil,
                           preferredGameWindowID: CGWindowID? = nil) async throws -> WindowSource? {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let sources = content.windows.compactMap { window -> WindowSource? in
            guard let owner = window.owningApplication, owner.processID == processID,
                  window.windowLayer == 0, window.isOnScreen,
                  windowID == nil || window.windowID == windowID else { return nil }
            let source = WindowSource(window: window, owner: owner)
            guard source.width.isFinite, source.height.isFinite, source.width >= 1, source.height >= 1 else { return nil }
            if windowID != nil { return source }
            // Retina 窗口的逻辑尺寸可能很小，按实际捕获像素过滤工具窗口。
            guard source.width >= 800, source.height >= 450,
                  (1.25...3.6).contains(source.width / source.height) else { return nil }
            return source
        }
        if windowID != nil { return sources.first }
        if let preferredGameWindowID, let selected = sources.first(where: { $0.windowID == preferredGameWindowID }) {
            return selected
        }
        return sources.max {
            let lhsTitle = isGameTitle($0.target.title)
            let rhsTitle = isGameTitle($1.target.title)
            if lhsTitle != rhsTitle { return rhsTitle }
            return $0.width * $0.height < $1.width * $1.height
        }
    }

    /// 按捕获窗口 ID 读取实际边界。全屏标题栏等同进程辅助窗口也可能排在游戏画面前面。
    static func windowBounds(_ id: CGWindowID, processID: pid_t) -> CGRect? {
        guard let windows = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
              let info = windows.first(where: { $0[kCGWindowNumber as String] as? CGWindowID == id }),
              info[kCGWindowOwnerPID as String] as? pid_t == processID,
              let raw = info[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: raw as CFDictionary),
              !bounds.isEmpty else { return nil }
        return bounds
    }

    /// 台前调度缩放时，旧过滤器可能保留先前的尺寸。
    static func windowSize(_ id: CGWindowID, processID: pid_t) -> CGSize? {
        windowBounds(id, processID: processID)?.size
    }

    private static func isGameTitle(_ title: String) -> Bool {
        title == "原神" || title.localizedCaseInsensitiveCompare("Genshin Impact") == .orderedSame
    }

    static func tap(_ key: Int, in app: NSRunningApplication, holdDuration: Duration = .milliseconds(10),
                    onKeyDown: ((ContinuousClock.Instant) -> Void)? = nil) async throws {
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
        down.setIntegerValueField(.eventSourceUserData, value: syntheticInputTag)
        up.setIntegerValueField(.eventSourceUserData, value: syntheticInputTag)
        down.post(tap: .cghidEventTap)
        defer {
            if isForeground(app) { up.post(tap: .cghidEventTap) }
            else if !app.isTerminated { up.postToPid(app.processIdentifier) }
        }
        onKeyDown?(.now)
        try await Task.sleep(for: holdDuration)
    }

    /// 在前台游戏窗口发送一次滚轮事件，供拾取列表溢出时翻阅后续物品。
    static func scroll(lines: Int32, in app: NSRunningApplication) async throws {
        try Task.checkCancellation()
        guard CGPreflightPostEventAccess() else { throw failure("缺少辅助功能授权，已取消滚动。") }
        guard isForeground(app), let source = CGEventSource(stateID: .combinedSessionState),
              let event = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 1,
                                  wheel1: lines, wheel2: 0, wheel3: 0) else {
            throw failure("系统无法创建滚动事件。")
        }
        event.setIntegerValueField(.eventSourceUserData, value: syntheticInputTag)
        event.post(tap: .cghidEventTap)
        try await Task.sleep(for: .milliseconds(50))
    }

    nonisolated static func failure(_ message: String) -> NSError {
        NSError(domain: "io.bettergi.mac.prototype", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
