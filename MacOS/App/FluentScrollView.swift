import AppKit
import SwiftUI

/// 保留 SwiftUI 滚动容器，给它的 AppKit 滑块换上 Fluent 绘制。
struct FluentScrollView<Content: View>: View {
    var axes: Axis.Set = .vertical
    var hiddenIndicators: Axis.Set = []
    @ViewBuilder var content: Content
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ScrollView(axes) {
            content.background {
                FluentScrollerAttachment(axes: axes.subtracting(hiddenIndicators), dark: colorScheme == .dark)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
        }
        .scrollIndicators(.hidden, axes: hiddenIndicators)
    }
}

private struct FluentScrollerAttachment: NSViewRepresentable {
    let axes: Axis.Set
    let dark: Bool

    func makeNSView(context: Context) -> AttachmentView { AttachmentView() }

    func updateNSView(_ view: AttachmentView, context: Context) {
        view.axes = axes
        view.dark = dark
        view.attachScrollbars()
    }

    final class AttachmentView: NSView {
        var axes: Axis.Set = []
        var dark = true
        private var attaching = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            Task { [weak self] in self?.attachScrollbars() }
        }

        override func layout() {
            super.layout()
            attachScrollbars()
        }

        func attachScrollbars() {
            guard !attaching, let scrollView = enclosingScrollView else { return }
            attaching = true
            defer { attaching = false }

            if axes.contains(.vertical), let scroller = scrollView.verticalScroller,
               let styled = configure(scroller, vertical: true) {
                scrollView.verticalScroller = styled
            }
            if axes.contains(.horizontal), let scroller = scrollView.horizontalScroller,
               let styled = configure(scroller, vertical: false) {
                scrollView.horizontalScroller = styled
            }
        }

        private func configure(_ original: NSScroller, vertical: Bool) -> FluentScroller? {
            if let styled = original as? FluentScroller {
                styled.dark = dark
                return nil
            }
            let initialFrame = vertical ? NSRect(x: 0, y: 0, width: 14, height: 100)
                : NSRect(x: 0, y: 0, width: 100, height: 14)
            let styled = FluentScroller(frame: original.frame.isEmpty ? initialFrame : original.frame)
            styled.dark = dark
            styled.scrollerStyle = original.scrollerStyle
            styled.controlSize = original.controlSize
            styled.knobStyle = original.knobStyle
            styled.knobProportion = original.knobProportion
            styled.doubleValue = original.doubleValue
            styled.isEnabled = original.isEnabled
            styled.target = original.target
            styled.action = original.action
            return styled
        }
    }
}
