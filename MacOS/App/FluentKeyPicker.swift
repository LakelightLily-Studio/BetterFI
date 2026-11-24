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
    @State private var hoveredKey: String?
    @State private var fieldFrame = CGRect.zero
    @State private var eventMonitor: Any?
    @State private var regionTracker = KeyPickerRegionTracker()

    private var theme: FluentTheme { FluentTheme(dark: colorScheme == .dark) }
    private var menuHeight: CGFloat { CGFloat(keys.count) * 34 + 8 }

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 8) {
                Text(selection)
                Spacer(minLength: 8)
                FluentIcon(symbol: "ChevronDown12", size: 12)
                    .rotationEffect(.degrees(open ? 180 : 0))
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
        VStack(spacing: 2) {
            ForEach(keys, id: \.self) { key in
                Button {
                    choose(key)
                    close()
                } label: {
                    HStack(spacing: 8) {
                        Text(key)
                        Spacer(minLength: 20)
                        if selection == key {
                            FluentIcon(symbol: "Checkmark16", size: 14)
                                .foregroundStyle(theme.accent)
                        }
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(
                        hoveredKey == key ? theme.hover : selection == key ? theme.accent.opacity(0.08) : .clear,
                        in: RoundedRectangle(cornerRadius: 4)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.083)) {
                        hoveredKey = hovering ? key : nil
                    }
                }
            }
        }
        .padding(4)
        .frame(width: max(80, fieldFrame.width), height: menuHeight)
        .background(theme.flyout, in: RoundedRectangle(cornerRadius: 8))
        .background {
            KeyPickerRegionRepresentable(tracker: regionTracker, region: .menu)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(theme.strongStroke, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(theme.dark ? 0.32 : 0.17), radius: 12, y: 5)
    }

    private var menuTransition: AnyTransition {
        if reduceMotion { return .opacity }
        return .opacity.combined(with: .scale(scale: 0.96, anchor: .topLeading))
            .combined(with: .offset(y: -4))
    }

    private func toggle() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
            open.toggle()
        }
    }

    private func close() {
        withAnimation(reduceMotion ? nil : .easeIn(duration: 0.10)) {
            open = false
        }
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
