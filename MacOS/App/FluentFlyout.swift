import AppKit
import SwiftUI

/// Fluent 下拉框和菜单共用的弹出列表，菜单项沿用其原版标签和命令。
struct FluentFlyout<Label: View, Contents: View>: View {
    let action: String
    @ViewBuilder var label: Label
    @ViewBuilder var contents: Contents
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var open = false
    @State private var fieldFrame = CGRect.zero
    @State private var eventMonitor: Any?
    @State private var regionTracker = FlyoutRegionTracker()

    private var theme: FluentTheme { FluentTheme(dark: colorScheme == .dark) }

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 8) {
                label
                FluentIcon(symbol: "ChevronDown12", size: 10)
            }
        }
        .buttonStyle(FluentButtonStyle())
        .accessibilityLabel(action)
        .accessibilityValue(open ? "已展开" : "已折叠")
        .background {
            ZStack {
                GeometryReader { proxy in
                    Color.clear.preference(key: FlyoutFrameKey.self, value: proxy.frame(in: .global))
                }
                FlyoutRegionRepresentable(tracker: regionTracker, region: .field)
            }
        }
        .overlay(alignment: .topLeading) {
            if open {
                menu
                    .offset(y: fieldFrame.height + 1)
                    .transition(.asymmetric(insertion: .offset(y: -90), removal: .identity))
                    .zIndex(100)
            }
        }
        .onPreferenceChange(FlyoutFrameKey.self) { frame in
            Task { @MainActor in fieldFrame = frame }
        }
        .onChange(of: open) { _, value in updateDismissMonitor(value) }
        .onExitCommand { close() }
        .onDisappear {
            if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        }
        .zIndex(open ? 100 : 0)
    }

    private var menu: some View {
        VStack(alignment: .leading, spacing: 0) {
            contents
        }
        .padding(.vertical, 3)
        .frame(minWidth: max(140, fieldFrame.width))
        .background(theme.flyout, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(theme.flyoutStroke, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.135), radius: 10, y: 5)
        .background {
            FlyoutRegionRepresentable(tracker: regionTracker, region: .menu)
        }
        .environment(\.dismissFluentFlyout, { close() })
    }

    private func toggle() {
        if open {
            close()
        } else {
            if !reduceMotion {
                withAnimation(.timingCurve(0.075, 0.82, 0.165, 1, duration: 0.167)) { open = true }
            } else {
                open = true
            }
        }
    }

    private func close() {
        withAnimation(nil) { open = false }
    }

    /// 点击下拉框和菜单之外的区域时关闭菜单。
    private func updateDismissMonitor(_ shouldInstall: Bool) {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
        guard shouldInstall else { return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { event in
            guard let window = event.window else { return event }
            let point = event.locationInWindow
            if !regionTracker.contains(window: window, point: point) {
                Task { @MainActor in close() }
            }
            return event
        }
    }
}

/// 记录触发按钮与菜单的真实 AppKit 区域，用于判断点击是否落在菜单外。
@MainActor
private final class FlyoutRegionTracker {
    weak var fieldView: NSView?
    weak var menuView: NSView?

    func contains(window: NSWindow, point: NSPoint) -> Bool {
        [fieldView, menuView].contains { view in
            guard let view, view.window === window else { return false }
            return view.bounds.contains(view.convert(point, from: nil))
        }
    }
}

private struct FlyoutRegionRepresentable: NSViewRepresentable {
    let tracker: FlyoutRegionTracker
    let region: Region

    enum Region { case field, menu }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        update(tracker: tracker, region: region, view: view)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        update(tracker: tracker, region: region, view: view)
    }

    private func update(tracker: FlyoutRegionTracker, region: Region, view: NSView) {
        switch region {
        case .field: tracker.fieldView = view
        case .menu: tracker.menuView = view
        }
    }
}

/// 把菜单本身和触发按钮都登记为可点击区域，避免刚打开就被关闭。
private struct FlyoutFrameKey: PreferenceKey {
    static let defaultValue = CGRect.zero

    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        value = nextValue()
    }
}

private struct DismissFluentFlyoutKey: EnvironmentKey {
    static let defaultValue: @MainActor @Sendable () -> Void = {}
}

extension EnvironmentValues {
    var dismissFluentFlyout: @MainActor @Sendable () -> Void {
        get { self[DismissFluentFlyoutKey.self] }
        set { self[DismissFluentFlyoutKey.self] = newValue }
    }
}
