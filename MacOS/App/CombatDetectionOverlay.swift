import AppKit

/// 绘制识别框和状态文字的非激活面板，键鼠事件继续由游戏接收。
@MainActor
final class CombatDetectionOverlay {
    struct Region: Decodable, Sendable {
        let x: Double
        let y: Double
        let width: Double
        let height: Double

        var center: MapScreenPoint { MapScreenPoint(x: x + width / 2, y: y + height / 2) }
    }

    private var panel: NSPanel?
    private let stroke = CAShapeLayer()
    private let captionLayer = CATextLayer()

    func show(_ region: Region, within game: CGRect, caption: String? = nil, color: NSColor = .systemGreen) {
        guard let screenTop = NSScreen.screens.first?.frame.maxY else { hide(); return }
        let frame = CGRect(x: game.minX, y: screenTop - game.maxY, width: game.width, height: game.height)
        let panel = panel ?? makePanel()
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        let box = CGRect(x: region.x * frame.width, y: (1 - region.y - region.height) * frame.height,
                         width: region.width * frame.width, height: region.height * frame.height).insetBy(dx: -2, dy: -2)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stroke.path = CGPath(rect: box, transform: nil)
        stroke.strokeColor = color.cgColor
        captionLayer.isHidden = caption == nil
        if let caption {
            let font = NSFont.systemFont(ofSize: 12, weight: .medium)
            let width = min(frame.width, ceil((caption as NSString).size(withAttributes: [.font: font]).width) + 12)
            captionLayer.frame = CGRect(x: max(0, min(box.minX, frame.width - width)),
                                        y: min(box.maxY + 3, frame.height - 20), width: width, height: 19)
            captionLayer.contentsScale = panel.screen?.backingScaleFactor ?? 2
            captionLayer.string = NSAttributedString(string: caption, attributes: [.font: font, .foregroundColor: color])
        }
        CATransaction.commit()
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func hide() { panel?.orderOut(nil) }

    private func makePanel() -> NSPanel {
        let window = DrawingPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: true)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isMovable = false
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = true
        window.ignoresMouseEvents = true
        window.animationBehavior = .none
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let canvas = NSView()
        canvas.wantsLayer = true
        stroke.lineWidth = 2
        stroke.strokeColor = NSColor.systemGreen.cgColor
        stroke.fillColor = nil
        canvas.layer?.addSublayer(stroke)
        captionLayer.alignmentMode = .center
        captionLayer.backgroundColor = NSColor.black.withAlphaComponent(0.8).cgColor
        captionLayer.cornerRadius = 3
        canvas.layer?.addSublayer(captionLayer)
        window.contentView = canvas
        panel = window
        return window
    }

    private final class DrawingPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }
}
