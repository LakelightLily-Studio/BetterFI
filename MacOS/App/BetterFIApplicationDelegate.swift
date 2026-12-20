import AppKit

/// 程序坞和 Finder 重新打开 BetterFI 时，把交互交还给实际的主窗口。
@MainActor
final class BetterFIApplicationDelegate: NSObject, NSApplicationDelegate {
    weak var mainWindow: NSWindow?
    var shutdown: (() -> Void)?

    func applicationWillTerminate(_ notification: Notification) {
        shutdown?()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // 主窗口已关闭时，由 SwiftUI 按场景定义重新创建。
        !showMainWindow()
    }

    @discardableResult
    func showMainWindow() -> Bool {
        guard let window = mainWindow, window.isVisible || window.isMiniaturized else { return false }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        window.attachedSheet?.makeKey()
        return true
    }
}
