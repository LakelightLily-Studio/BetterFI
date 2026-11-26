import AppKit
import Observation
import SwiftUI

/// 保留 NSWindow 的系统行为，由自绘标题栏发起对应操作。
@MainActor
@Observable
final class FluentWindowBridge {
    weak var window: NSWindow?
    private(set) var isZoomed = false
    private var restoreFrame: NSRect?
    private let onAttach: ((NSWindow) -> Void)?

    init(onAttach: ((NSWindow) -> Void)? = nil) {
        self.onAttach = onAttach
    }

    /// 最小化标题栏所属窗口。
    func minimize() {
        window?.miniaturize(nil)
    }

    /// 关闭标题栏所属窗口。
    func close() {
        window?.performClose(nil)
    }

    func toggleZoom() {
        guard let window else { return }
        if let restoreFrame {
            window.setFrame(restoreFrame, display: true, animate: false)
            self.restoreFrame = nil
            isZoomed = false
        } else if let screen = window.screen {
            restoreFrame = window.frame
            window.setFrame(screen.visibleFrame, display: true, animate: false)
            isZoomed = true
        }
    }

    func attach(_ window: NSWindow) {
        self.window = window
        if !window.styleMask.contains(.fullSizeContentView) {
            window.styleMask.insert(.fullSizeContentView)
        }
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = true
        }
        onAttach?(window)
    }
}

/// 标题栏进入窗口时立即绑定窗口，避免弹出窗口的标题栏按钮拿不到 NSWindow。
struct FluentWindowAccessor: NSViewRepresentable {
    let bridge: FluentWindowBridge

    func makeNSView(context: Context) -> AccessorView {
        let view = AccessorView()
        view.bridge = bridge
        return view
    }

    func updateNSView(_ view: AccessorView, context: Context) {
        if view.bridge !== bridge {
            view.bridge = bridge
            if let window = view.window { bridge.attach(window) }
        }
    }

    final class AccessorView: NSView {
        weak var bridge: FluentWindowBridge?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { bridge?.attach(window) }
        }
    }
}

/// 自绘标题栏的拖动区域，双击切换最大化并保留系统窗口拖动。
struct FluentWindowDragRegion: NSViewRepresentable {
    let bridge: FluentWindowBridge

    func makeNSView(context: Context) -> DragView {
        let view = DragView()
        view.bridge = bridge
        return view
    }

    func updateNSView(_ view: DragView, context: Context) {}

    final class DragView: NSView {
        weak var bridge: FluentWindowBridge?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { bridge?.attach(window) }
        }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                bridge?.toggleZoom()
            } else if bridge?.isZoomed != true {
                window?.performDrag(with: event)
            }
        }
    }
}
