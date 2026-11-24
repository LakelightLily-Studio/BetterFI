import AppKit

/// 应用级点击监听，点击任何非文本输入区域时结束当前文本编辑焦点。
@MainActor
enum FluentFocusMonitor {
    private static var eventMonitor: Any?

    static func install() {
        guard eventMonitor == nil else { return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { event in
            guard let window = event.window,
                  window.firstResponder is NSTextView || window.firstResponder is NSTextField else {
                return event
            }
            let point = window.contentView?.convert(event.locationInWindow, from: nil)
            let hitView = point.flatMap { window.contentView?.hitTest($0) }
            guard !isTextInput(hitView) else { return event }
            window.makeFirstResponder(nil)
            return event
        }
    }

    private static func isTextInput(_ view: NSView?) -> Bool {
        var current = view
        while let candidate = current {
            if candidate is NSTextView || candidate is NSTextField || candidate is NSComboBox ||
                (candidate as? NSScrollView)?.documentView is NSTextView {
                return true
            }
            current = candidate.superview
        }
        return false
    }
}
