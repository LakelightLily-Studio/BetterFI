import AppKit
import QuartzCore

/// 用 WPF-UI 的滑块宽度、滑轨色和 160 毫秒过渡绘制 AppKit 滚动条。
final class FluentScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }

    var dark = true {
        didSet { if oldValue != dark { needsDisplay = true } }
    }

    private var hoverArea: NSTrackingArea?
    private var hoverProgress: CGFloat = 0
    private var hoverFrom: CGFloat = 0
    private var hoverTarget: CGFloat = 0
    private var hoverStart: CFTimeInterval = 0
    private var hoverTimer: Timer?

    override func drawKnob() {
        let knob = rect(for: .knob)
        guard !knob.isEmpty else { return }
        let thickness = 6 + 2 * hoverProgress
        let vertical = bounds.height > bounds.width
        let thinKnob = vertical
            ? NSRect(x: knob.midX - thickness / 2, y: knob.minY, width: thickness, height: knob.height)
            : NSRect(x: knob.minX, y: knob.midY - thickness / 2, width: knob.width, height: thickness)
        NSColor(white: dark ? 1 : 0, alpha: dark ? 139.0 / 255 : 114.0 / 255).setFill()
        NSBezierPath(roundedRect: thinKnob, xRadius: 4, yRadius: 4).fill()
    }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {
        guard hoverProgress > 0 else { return }
        let tone: CGFloat = dark ? 44.0 / 255 : 249.0 / 255
        let vertical = bounds.height > bounds.width
        let track = vertical
            ? slotRect.insetBy(dx: max(0, (slotRect.width - 12) / 2), dy: 0)
            : slotRect.insetBy(dx: 0, dy: max(0, (slotRect.height - 12) / 2))
        NSColor(white: tone, alpha: hoverProgress).setFill()
        NSBezierPath(roundedRect: track, xRadius: 6, yRadius: 6).fill()
        drawCaret(vertical: vertical, atStart: true)
        drawCaret(vertical: vertical, atStart: false)
    }

    /// WPF-UI 在悬停时显示 12 点宽的上下箭头按钮。
    private func drawCaret(vertical: Bool, atStart: Bool) {
        guard hoverProgress > 0 else { return }
        NSColor(white: dark ? 1 : 0, alpha: (dark ? 139.0 / 255 : 114.0 / 255) * hoverProgress).setFill()
        let path = NSBezierPath()
        if vertical {
            let centerX = bounds.midX
            let top = isFlipped ? bounds.minY : bounds.maxY
            let sign: CGFloat = isFlipped ? 1 : -1
            let baseY = top + sign * (atStart ? 8 : -8)
            let tipY = baseY - sign * (atStart ? 4 : -4)
            path.move(to: NSPoint(x: centerX - 3, y: baseY))
            path.line(to: NSPoint(x: centerX + 3, y: baseY))
            path.line(to: NSPoint(x: centerX, y: tipY))
        } else {
            let centerY = bounds.midY
            let baseX = atStart ? bounds.minX + 8 : bounds.maxX - 8
            let tipX = baseX + (atStart ? -4 : 4)
            path.move(to: NSPoint(x: baseX, y: centerY - 3))
            path.line(to: NSPoint(x: baseX, y: centerY + 3))
            path.line(to: NSPoint(x: tipX, y: centerY))
        }
        path.close()
        path.fill()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        if event.trackingArea == hoverArea { animateHover(to: 1) }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if event.trackingArea == hoverArea { animateHover(to: 0) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            hoverTimer?.invalidate()
            hoverTimer = nil
            hoverProgress = 0
        }
    }

    private func animateHover(to target: CGFloat) {
        hoverTimer?.invalidate()
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            hoverTimer = nil
            hoverProgress = target
            needsDisplay = true
            return
        }
        hoverTarget = target
        hoverFrom = hoverProgress
        hoverStart = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1 / 60, target: self, selector: #selector(updateHover), userInfo: nil, repeats: true)
        hoverTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func updateHover() {
        let t = min(1, (CACurrentMediaTime() - hoverStart) / 0.16)
        hoverProgress = hoverFrom + (hoverTarget - hoverFrom) * t
        needsDisplay = true
        if t == 1 {
            hoverTimer?.invalidate()
            hoverTimer = nil
        }
    }
}
