import AppKit

/// 在原神窗口上绘制四个圆角计时器，并让鼠标事件穿过整个窗口。
@MainActor
final class SkillCooldownOverlay {
    final class Badge: NSView {
        private var textLayout: NSAttributedString?
        private var textOrigin = CGPoint.zero

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerCurve = .continuous
            setAccessibilityElement(true)
            setAccessibilityRole(.staticText)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            textLayout?.draw(at: textOrigin)
        }

        func update(_ text: String, font: NSFont, foreground: NSColor, background: NSColor,
                    unit: CGFloat, minimumTextWidth: CGFloat, topLeft: CGPoint, backingScale: CGFloat) {
            // 测量和绘制使用同一段文字，保留字形周围完整的标签留白。
            let layout = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: foreground])
            let textSize = layout.size()
            let width = ceil(max(minimumTextWidth, textSize.width) + 16 * unit)
            let height = ceil(textSize.height + 6 * unit)
            let badgeFrame = CGRect(x: topLeft.x, y: topLeft.y - height, width: width, height: height)
            if frame != badgeFrame { frame = badgeFrame }
            let origin = CGPoint(x: (width - textSize.width) / 2, y: (height - textSize.height) / 2)
            if textLayout != layout || textOrigin != origin {
                if textLayout?.string != text { setAccessibilityValue(text) }
                textLayout = layout
                textOrigin = origin
                needsDisplay = true
            }

            let fill = background.cgColor
            let border = foreground.withAlphaComponent(0.16 * foreground.alphaComponent * background.alphaComponent).cgColor
            if layer?.backgroundColor != fill { layer?.backgroundColor = fill }
            if layer?.borderColor != border { layer?.borderColor = border }
            layer?.borderWidth = 1 / backingScale
            layer?.cornerRadius = min(9 * unit, height / 2)
        }
    }

    private let settings: SkillCooldownSettings
    private var panel: NSPanel?
    private var badges: [Badge] = []

    init(settings: SkillCooldownSettings) {
        self.settings = settings
    }

    func render(remaining: [Double?], estimated: Set<Int>, offsetY: Double, imageSize: CGSize, window: CGRect) {
        guard settings[.scale] > 0, let screenTop = NSScreen.screens.first?.frame.maxY,
              remaining.contains(where: { value in value.map { !settings.hideWhenZero || $0 > 0 } ?? false }) else { hide(); return }
        let frame = CGRect(x: window.minX, y: screenTop - window.maxY, width: window.width, height: window.height)
        let panel = panel ?? makePanel()
        if panel.frame != frame { panel.setFrame(frame, display: false) }

        let scale = min(imageSize.width / 1920, 1)
        let pointsPerPixel = window.width / imageSize.width
        let unit = scale * pointsPerPixel * settings[.scale]
        let font = NSFont.monospacedDigitSystemFont(ofSize: 22 * unit, weight: .semibold)
        let format = FloatingPointFormatStyle<Double>.number.grouping(.never).precision(.fractionLength(1))
        let minimumTextWidth = (88.8.formatted(format) as NSString).size(withAttributes: [.font: font]).width
        let x = window.width - (1920 - settings[.x]) * scale * pointsPerPixel
        let normalText = settings.color(.textNormal)
        let normalBackground = settings.color(.backgroundNormal)
        let readyText = settings.color(.textReady)
        let readyBackground = settings.color(.backgroundReady)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, badge) in badges.enumerated() {
            guard remaining.indices.contains(i), let seconds = remaining[i] else { badge.isHidden = true; continue }
            badge.isHidden = settings.hideWhenZero && seconds <= 0
            guard !badge.isHidden else { continue }
            let displayed = (seconds * 10).rounded() / 10
            let ready = displayed < 0.8
            let y = (settings[.y] + offsetY + Double(i) * settings[.gap]) * scale / imageSize.height
            let prefix = estimated.contains(i) ? "≈" : ""
            badge.update(prefix + displayed.formatted(format), font: font, foreground: ready ? readyText : normalText,
                         background: ready ? readyBackground : normalBackground, unit: unit,
                         minimumTextWidth: minimumTextWidth, topLeft: CGPoint(x: x, y: frame.height * (1 - y)),
                         backingScale: panel.backingScaleFactor)
        }
        CATransaction.commit()
        panel.contentView?.isHidden = false
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func hide() {
        panel?.contentView?.isHidden = true
    }

    /// 会话结束才移出窗口排序。短暂漏识和零冷却只更新绘制内容。
    func detach() {
        hide()
        if panel?.isVisible == true { panel?.orderOut(nil) }
    }

    private func makePanel() -> NSPanel {
        let window = DisplayPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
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
        badges = (0..<4).map { _ in
            let badge = Badge()
            canvas.addSubview(badge)
            return badge
        }
        window.contentView = canvas
        panel = window
        return window
    }

    /// 只承载绘制，游戏继续拥有键盘焦点。
    private final class DisplayPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }
}
