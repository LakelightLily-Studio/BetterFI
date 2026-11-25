import AppKit
import SwiftUI

/// 下拉菜单的窗口级承载器，避免被卡片圆角、裁剪和滚动容器截断。
@MainActor
final class FluentPopupCenter: ObservableObject {
    static let shared = FluentPopupCenter()

    struct Presentation: Identifiable {
        let id = UUID()
        let anchor: CGPoint
        let sourceRect: CGRect?
        let width: CGFloat?
        let estimatedWidth: CGFloat
        let estimatedHeight: CGFloat
        let content: AnyView
        let onClose: () -> Void
    }

    @Published private(set) var presentation: Presentation?
    private(set) var rootFrame = CGRect.zero
    private var bounds: CGRect?
    private var monitor: Any?
    private var installed = false

    private init() {}

    func present<Content: View>(anchor: CGPoint, sourceRect: CGRect?, width: CGFloat?,
                                estimatedWidth: CGFloat, estimatedHeight: CGFloat,
                                onClose: @escaping () -> Void,
                                @ViewBuilder content: () -> Content) {
        if presentation != nil { close() }
        let value = Presentation(
            anchor: anchor,
            sourceRect: sourceRect,
            width: width,
            estimatedWidth: estimatedWidth,
            estimatedHeight: estimatedHeight,
            content: AnyView(content()),
            onClose: onClose
        )
        bounds = nil
        installMonitor()
        withAnimation(.timingCurve(0.075, 0.82, 0.165, 1, duration: 0.167)) {
            presentation = value
        }
    }

    func close() {
        guard let value = presentation else {
            bounds = nil
            return
        }
        withAnimation(nil) { presentation = nil }
        bounds = nil
        value.onClose()
    }

    func updateBounds(_ rect: CGRect) {
        bounds = rect
    }

    func updateRootFrame(_ rect: CGRect) {
        if abs(rect.minX - rootFrame.minX) > 0.25 || abs(rect.minY - rootFrame.minY) > 0.25 ||
            abs(rect.width - rootFrame.width) > 0.25 || abs(rect.height - rootFrame.height) > 0.25 {
            rootFrame = rect
        }
    }

    private func installMonitor() {
        guard !installed else { return }
        installed = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { event in
            let type = event.type
            let location = event.locationInWindow
            let isEscape = type == .keyDown && event.keyCode == 53
            let handled = MainActor.assumeIsolated {
                FluentPopupCenter.shared.handle(type: type, location: location, isEscape: isEscape)
            }
            return handled ? nil : event
        }
    }

    private func handle(type: NSEvent.EventType, location: CGPoint, isEscape: Bool) -> Bool {
        guard let presentation else { return false }
        switch type {
        case .leftMouseDown:
            if presentation.sourceRect?.contains(location) == true {
                return false
            }
            if bounds?.contains(location) == true {
                return false
            }
            close()
            return true
        case .rightMouseDown:
            close()
            return false
        case .keyDown:
            if isEscape {
                close()
                return true
            }
            return false
        default:
            return false
        }
    }
}

/// 记录下拉按钮在窗口中的区域，用于弹出定位和点击回传。
@MainActor
final class FluentPopupSource {
    weak var view: NSView?

    var frame: CGRect? {
        guard let view, view.window != nil else { return nil }
        return view.convert(view.bounds, to: nil)
    }
}

struct FluentPopupSourceProbe: NSViewRepresentable {
    let source: FluentPopupSource

    func makeNSView(context: Context) -> SourceView {
        let view = SourceView()
        view.source = source
        source.view = view
        return view
    }

    func updateNSView(_ view: SourceView, context: Context) {
        view.source = source
        source.view = view
    }

    final class SourceView: NSView {
        weak var source: FluentPopupSource?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { source?.view = self }
        }
    }
}

/// 主窗口顶层的下拉菜单层。
struct FluentPopupHost: View {
    @ObservedObject private var center = FluentPopupCenter.shared

    var body: some View {
        GeometryReader { proxy in
            if let presentation = center.presentation {
                let root = center.rootFrame
                let frame = root.width > 0 ? root : CGRect(origin: .zero, size: proxy.size)
                let width = min(presentation.width ?? presentation.estimatedWidth, proxy.size.width)
                let x = min(max(0, presentation.anchor.x - frame.minX), max(0, proxy.size.width - width))
                let below = min(max(0, frame.maxY - presentation.anchor.y), proxy.size.height)
                let above = min(max(0, frame.maxY - (presentation.sourceRect?.maxY ?? presentation.anchor.y) - 1),
                                proxy.size.height)
                let opensAbove = presentation.estimatedHeight > proxy.size.height - below
                    && above > proxy.size.height - below
                let room = opensAbove ? above : proxy.size.height - below
                let alignment: Alignment = opensAbove ? .bottomLeading : .topLeading
                ZStack(alignment: .topLeading) {
                    Color.clear
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .onTapGesture { center.close() }
                        .accessibilityHidden(true)

                    ViewThatFits(in: .vertical) {
                        presentation.content.fixedSize(horizontal: false, vertical: true)
                        FluentScrollView {
                            presentation.content.fixedSize(horizontal: false, vertical: true)
                        }
                        .background(.background, in: RoundedRectangle(cornerRadius: 8))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .frame(width: width)
                    .background { FluentPopupBoundsProbe() }
                    .frame(height: max(0, room), alignment: alignment)
                    .offset(x: x, y: opensAbove ? 0 : below)
                    .transition(.opacity)
                        .id(presentation.id)
                }
            }
        }
        .allowsHitTesting(center.presentation != nil)
    }
}

/// 标记主窗口根视图在窗口中的位置，供窗口级下拉菜单换算坐标。
struct FluentPopupRootProbe: NSViewRepresentable {
    func makeNSView(context: Context) -> ProbeView { ProbeView() }

    func updateNSView(_ view: ProbeView, context: Context) {
        view.report()
    }

    final class ProbeView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            report()
        }

        override func layout() {
            super.layout()
            report()
        }

        func report() {
            guard window != nil else { return }
            FluentPopupCenter.shared.updateRootFrame(convert(bounds, to: nil))
        }
    }
}

private struct FluentPopupBoundsProbe: NSViewRepresentable {
    func makeNSView(context: Context) -> ProbeView { ProbeView() }

    func updateNSView(_ view: ProbeView, context: Context) {}

    final class ProbeView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            report()
        }

        override func layout() {
            super.layout()
            report()
        }

        func report() {
            guard window != nil else { return }
            FluentPopupCenter.shared.updateBounds(convert(bounds, to: nil))
        }
    }
}
