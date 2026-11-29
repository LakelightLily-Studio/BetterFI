import AppKit

/// 绘制已定位的点位，只有按住 Option 时才处理大地图标点上的鼠标事件。
@MainActor
final class MapMaskCanvas: NSView {
    struct Marker {
        let id: Int
        let location: CGPoint
        let size: CGFloat
        let icon: NSImage?
        let tint: NSColor
    }

    var markers: [Marker] = [] { didSet { needsDisplay = true } }
    var isMiniMap = false
    var miniMapArea: CGRect?
    var onMarker: ((Int, Bool, CGPoint) -> Void)?
    override var isFlipped: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        if let miniMapArea { NSBezierPath(ovalIn: miniMapArea).addClip() }
        for marker in markers {
            let side = marker.size
            let box = CGRect(x: marker.location.x - side / 2, y: marker.location.y - side / 2, width: side, height: side)
            guard dirtyRect.intersects(box) else { continue }
            let background = NSBezierPath(ovalIn: box)
            if let icon = marker.icon {
                NSColor.black.withAlphaComponent(0.72).setFill()
                background.fill()
                icon.draw(in: box.insetBy(dx: side / 8, dy: side / 8), from: .zero,
                          operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            } else {
                marker.tint.setFill()
                background.fill()
            }
            NSColor.white.withAlphaComponent(0.9).setStroke()
            background.lineWidth = 1
            background.stroke()
        }
    }

    func marker(at point: CGPoint) -> Marker? {
        var distance = CGFloat.infinity
        var hit: Marker?
        for marker in markers {
            let next = hypot(marker.location.x - point.x, marker.location.y - point.y)
            if next <= marker.size / 2 + 3, next < distance {
                distance = next
                hit = marker
            }
        }
        return hit
    }

    override func mouseDown(with event: NSEvent) { handle(event, hide: false) }
    override func rightMouseDown(with event: NSEvent) { handle(event, hide: true) }

    private func handle(_ event: NSEvent, hide: Bool) {
        guard !isMiniMap, event.modifierFlags.contains(.option),
              let hit = marker(at: convert(event.locationInWindow, from: nil)) else { return }
        onMarker?(hit.id, hide, hit.location)
    }
}
