import AppKit
import SwiftUI

/// 纯自绘的拾取键下拉框，包含 Fluent 动效、悬停反馈和键盘关闭。
struct FluentKeyPicker: View {
    let keys: [String]
    let selection: String
    let choose: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var open = false
    @State private var fieldFrame = CGRect.zero
    @State private var eventMonitor: Any?
    @State private var regionTracker = KeyPickerRegionTracker()

    private var theme: FluentTheme { FluentTheme(dark: colorScheme == .dark) }

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 8) {
                Text(selection)
                Spacer(minLength: 8)
                FluentIcon(symbol: "ChevronDown24", size: 11)
                    .foregroundStyle(theme.secondary)
                    .rotationEffect(.degrees(open ? 180 : 0))
                    .animation(reduceMotion ? nil : .linear(duration: 0.167), value: open)
            }
            .frame(minWidth: 62)
        }
        .buttonStyle(FluentButtonStyle())
        .accessibilityLabel("选择拾取按键")
        .accessibilityValue(open ? "已展开" : "已折叠")
        .background {
            ZStack {
                GeometryReader { proxy in
                    Color.clear
                        .preference(key: KeyPickerFrameKey.self, value: proxy.frame(in: .global))
                }
                KeyPickerRegionRepresentable(tracker: regionTracker, region: .field)
            }
        }
        .overlay(alignment: .topLeading) {
            if open {
                menu
                    .offset(y: fieldFrame.height + 4)
                    .transition(menuTransition)
                    .zIndex(100)
            }
        }
        .onPreferenceChange(KeyPickerFrameKey.self) { frame in
            Task { @MainActor in fieldFrame = frame }
        }
        .onChange(of: open) { _, isOpen in updateDismissMonitor(isOpen) }
        .onExitCommand { close() }
        .onDisappear {
            if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        }
        .zIndex(open ? 100 : 0)
    }

    private var menu: some View {
        VStack(spacing: 0) {
            ForEach(keys, id: \.self) { key in
                Button {
                    choose(key)
                    close()
                } label: {
                    HStack(spacing: 8) {
                        if selection == key {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(theme.accent)
                                .frame(width: 3, height: 16)
                        }
                        Text(key)
                        Spacer(minLength: 20)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(height: 33)
                    .contentShape(Rectangle())
                }
                .buttonStyle(FluentButtonStyle(appearance: .navigation))
                .padding(.horizontal, 6)
                .padding(.top, 4)
            }
        }
        .padding(.top, 4)
        .padding(.bottom, 6)
        .frame(width: max(80, fieldFrame.width))
        .background(theme.flyout, in: RoundedRectangle(cornerRadius: 8))
        .background {
            KeyPickerRegionRepresentable(tracker: regionTracker, region: .menu)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(theme.flyoutStroke, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.135), radius: 10, y: 5)
    }

    private var menuTransition: AnyTransition {
        reduceMotion ? .identity : .asymmetric(insertion: .offset(y: -90), removal: .identity)
    }

    private func toggle() {
        if open {
            close()
        } else if reduceMotion {
            open = true
        } else {
            withAnimation(.timingCurve(0.075, 0.82, 0.165, 1, duration: 0.167)) {
                open = true
            }
        }
    }

    private func close() {
        withAnimation(nil) { open = false }
    }

    /// 点击下拉框与菜单之外的区域时关闭菜单。
    private func updateDismissMonitor(_ shouldInstall: Bool) {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
        guard shouldInstall else { return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { event in
            guard let window = event.window else { return event }
            let point = event.locationInWindow
            Task { @MainActor in
                if !regionTracker.contains(window: window, point: point) { close() }
            }
            return event
        }
    }
}

/// 标记下拉框和菜单的真实 AppKit 区域，用于可靠判断点击是否发生在菜单内部。
@MainActor
private final class KeyPickerRegionTracker {
    weak var fieldView: NSView?
    weak var menuView: NSView?

    func contains(window: NSWindow, point: NSPoint) -> Bool {
        [fieldView, menuView].contains { view in
            guard let view, view.window === window else { return false }
            return view.bounds.contains(view.convert(point, from: nil))
        }
    }
}

private struct KeyPickerRegionRepresentable: NSViewRepresentable {
    let tracker: KeyPickerRegionTracker
    let region: Region

    enum Region {
        case field
        case menu
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        update(tracker: tracker, region: region, view: view)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        update(tracker: tracker, region: region, view: view)
    }

    private func update(tracker: KeyPickerRegionTracker, region: Region, view: NSView) {
        switch region {
        case .field: tracker.fieldView = view
        case .menu: tracker.menuView = view
        }
    }
}

private struct KeyPickerFrameKey: PreferenceKey {
    static let defaultValue = CGRect.zero

    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        value = nextValue()
    }
}
