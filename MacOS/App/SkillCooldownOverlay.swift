import AppKit

/// 在原神窗口上按原版样式绘制四个计时器，并让鼠标事件穿过整个窗口。
@MainActor
final class SkillCooldownOverlay {
    private let settings: SkillCooldownSettings
    private var panel: NSPanel?
    private var labels: [NSTextField] = []

    init(settings: SkillCooldownSettings) {
        self.settings = settings
    }

    func render(remaining: [Double], offsetY: Double, imageSize: CGSize, content: CGRect, window: CGRect) {
        guard settings[.scale] > 0, let screenTop = NSScreen.screens.first?.frame.maxY,
              !settings.hideWhenZero || remaining.contains(where: { $0 > 0 }) else { hide(); return }
        let frame = CGRect(x: window.minX, y: screenTop - window.maxY, width: window.width, height: window.height)
        let panel = panel ?? makePanel()
        if panel.frame != frame { panel.setFrame(frame, display: false) }

        let scale = min(imageSize.width / 1920, 1)
        let pointsPerPixel = window.width * content.width / imageSize.width
        let font = NSFont.monospacedDigitSystemFont(ofSize: 26 * scale * pointsPerPixel * settings[.scale], weight: .regular)
        let x = (content.minX + content.width * (1 - (1920 - settings[.x]) * scale / imageSize.width)) * window.width
        let normalText = settings.color(.textNormal)
        let normalBackground = settings.color(.backgroundNormal)
        let readyText = settings.color(.textReady)
        let readyBackground = settings.color(.backgroundReady)
        for (i, label) in labels.enumerated() {
            let seconds = remaining[i]
            label.isHidden = settings.hideWhenZero && seconds <= 0
            guard !label.isHidden else { continue }
            let displayed = (seconds * 10).rounded() / 10
            let ready = displayed < 0.8
            let y = content.minY + content.height * (settings[.y] + offsetY + Double(i) * settings[.gap]) * scale / imageSize.height
            label.stringValue = displayed.formatted(.number.grouping(.never).precision(.fractionLength(1)))
            label.font = font
            label.textColor = ready ? readyText : normalText
            label.backgroundColor = ready ? readyBackground : normalBackground
            label.sizeToFit()
            label.setFrameOrigin(CGPoint(x: x, y: frame.height * (1 - y) - label.frame.height))
        }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func hide() {
        if panel?.isVisible == true { panel?.orderOut(nil) }
    }

    private func makePanel() -> NSPanel {
        let window = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: true)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isMovable = false
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.ignoresMouseEvents = true
        window.animationBehavior = .none
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let canvas = NSView()
        labels = (0..<4).map { _ in
            let label = NSTextField(labelWithString: "")
            label.drawsBackground = true
            canvas.addSubview(label)
            return label
        }
        window.contentView = canvas
        panel = window
        return window
    }
}
