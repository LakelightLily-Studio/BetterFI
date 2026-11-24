import AppKit
import SwiftUI

/// 多行输入框使用 AppKit 文本编辑能力，但边框、焦点线和滚动条均由 Fluent 自绘。
struct FluentMultilineTextField: View {
    @Binding var text: String
    let placeholder: String

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @State private var focused = false
    @State private var hovered = false

    private var theme: FluentTheme { FluentTheme(dark: colorScheme == .dark) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        let fill = !isEnabled ? theme.controlDisabled
            : focused ? theme.inputActive
            : hovered ? theme.controlHover : theme.control
        FluentTextEditor(text: $text, placeholder: placeholder, theme: theme, focused: $focused)
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 7)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(fill, in: shape)
            .overlay {
                if isEnabled {
                    FluentElevationBorder(shape: shape, top: theme.elevationTop, bottom: theme.elevationBottom)
                } else {
                    shape.strokeBorder(theme.controlStroke, lineWidth: 1).allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottom) {
                FluentBottomBorder(shape: shape, color: focused ? theme.accent : theme.controlStroke,
                                   thickness: focused ? 2 : 1)
            }
            .clipShape(shape)
            .onHover { hovered = $0 }
    }
}

/// 保留 NSTextView 的输入法、选择和撤销能力，由 NSScrollView 承载 Fluent 自定义滚动条。
private struct FluentTextEditor: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let theme: FluentTheme
    @Binding var focused: Bool

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.scrollerStyle = .overlay
        scrollView.autohidesScrollers = true
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.verticalScroller = makeScroller(vertical: true)
        scrollView.horizontalScroller = makeScroller(vertical: false)

        let textView = PlaceholderTextView()
        textView.placeholder = placeholder
        textView.delegate = context.coordinator
        textView.drawsBackground = false
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = true
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                  height: CGFloat.greatestFiniteMagnitude)
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                                       height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = false
        textView.autoresizingMask = [.width]
        scrollView.documentView = textView
        apply(theme, to: textView, scrollView: scrollView)
        textView.string = text
        context.coordinator.textView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? PlaceholderTextView else { return }
        context.coordinator.parent = self
        if textView.string != text { textView.string = text }
        textView.placeholder = placeholder
        textView.isEditable = context.environment.isEnabled
        apply(theme, to: textView, scrollView: scrollView)
    }

    private func makeScroller(vertical: Bool) -> FluentScroller {
        let frame = vertical ? NSRect(x: 0, y: 0, width: 14, height: 100)
            : NSRect(x: 0, y: 0, width: 100, height: 14)
        let scroller = FluentScroller(frame: frame)
        scroller.scrollerStyle = .overlay
        scroller.dark = theme.dark
        return scroller
    }

    private func apply(_ theme: FluentTheme, to textView: NSTextView, scrollView: NSScrollView) {
        textView.font = NSFont(name: "MiSans-Regular", size: 14) ?? .systemFont(ofSize: 14)
        textView.textColor = NSColor(theme.text)
        textView.insertionPointColor = NSColor(theme.accent)
        textView.selectedTextAttributes = [.backgroundColor: NSColor(theme.accent).withAlphaComponent(0.30)]
        textView.appearance = NSAppearance(named: theme.dark ? .darkAqua : .aqua)
        (textView as? PlaceholderTextView)?.placeholderColor = NSColor(theme.tertiary)
        (scrollView.verticalScroller as? FluentScroller)?.dark = theme.dark
        (scrollView.horizontalScroller as? FluentScroller)?.dark = theme.dark
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: FluentTextEditor
        weak var textView: NSTextView?

        init(parent: FluentTextEditor) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            parent.text = textView.string
            textView.needsDisplay = true
        }

        func textDidBeginEditing(_ notification: Notification) {
            parent.focused = true
        }

        func textDidEndEditing(_ notification: Notification) {
            parent.focused = false
        }
    }
}

/// 空内容时绘制自绘占位文字，避免引入额外的原生控件。
private final class PlaceholderTextView: NSTextView {
    var placeholder = ""
    var placeholderColor = NSColor.secondaryLabelColor {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholder.isEmpty else { return }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? NSFont.systemFont(ofSize: 14),
            .foregroundColor: placeholderColor,
            .paragraphStyle: paragraph
        ]
        let lineHeight = (font ?? NSFont.systemFont(ofSize: 14)).ascender -
            (font ?? NSFont.systemFont(ofSize: 14)).descender
        let origin = NSPoint(x: textContainerInset.width, y: textContainerInset.height)
        placeholder.draw(in: NSRect(origin: origin, size: NSSize(width: bounds.width - 4, height: lineHeight)),
                         withAttributes: attributes)
    }
}
