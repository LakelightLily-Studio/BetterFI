import AppKit
import SwiftUI

/// 一条右键菜单项，保留原版菜单的命令、图标、勾选和快捷键。
@MainActor
struct FluentContextMenuEntry: Identifiable {
    let id = UUID()
    var title = ""
    var icon: String?
    var isEnabled = true
    var isSeparator = false
    var isCheckable = false
    var isChecked = false
    var shortcut: String?
    var action: (() -> Void)?

    static func separator() -> FluentContextMenuEntry {
        FluentContextMenuEntry(isSeparator: true)
    }
}

/// 统一管理右键命中区域、弹出位置和关闭时机。
@MainActor
final class FluentContextMenuCenter: ObservableObject {
    static let shared = FluentContextMenuCenter()

    struct Presentation: Identifiable {
        let id = UUID()
        let entries: [FluentContextMenuEntry]
        let anchor: CGPoint
        let width: CGFloat
        let estimatedHeight: CGFloat
    }

    @Published private(set) var presentation: Presentation?
    private(set) var rootFrame = CGRect.zero
    private(set) var rootWindowNumber = 0

    private var regions: [WeakRegion] = []
    private var menuBounds: CGRect?
    private var monitor: Any?
    private var installed = false

    private struct WeakRegion {
        weak var view: FluentContextMenuRegion.RegionView?
    }

    private init() {
        installMonitor()
    }

    func register(_ view: FluentContextMenuRegion.RegionView) {
        regions.removeAll { $0.view == nil }
        if !regions.contains(where: { $0.view === view }) {
            regions.append(WeakRegion(view: view))
        }
        installMonitor()
    }

    func updateRootFrame(_ frame: CGRect, windowNumber: Int) {
        rootWindowNumber = windowNumber
        if abs(frame.minX - rootFrame.minX) > 0.25 || abs(frame.minY - rootFrame.minY) > 0.25 ||
            abs(frame.width - rootFrame.width) > 0.25 || abs(frame.height - rootFrame.height) > 0.25 {
            rootFrame = frame
        }
    }

    func updateMenuBounds(_ frame: CGRect) {
        menuBounds = frame
    }

    func close() {
        withAnimation(nil) { presentation = nil }
        menuBounds = nil
    }

    /// 诊断用：绕过鼠标事件，直接在主窗口中央弹出全局测试菜单。
    func presentGlobalSample() {
        guard rootFrame.width > 0 else { return }
        present(globalEntries(), at: CGPoint(x: rootFrame.midX, y: rootFrame.midY))
    }

    private func present(_ entries: [FluentContextMenuEntry], at point: CGPoint) {
        FluentPopupCenter.shared.close()
        let width = menuWidth(entries)
        let height = entries.reduce(CGFloat(6)) { partial, entry in
            partial + (entry.isSeparator ? 3 : 33)
        }
        let value = Presentation(entries: entries, anchor: point, width: width, estimatedHeight: height)
        menuBounds = nil
        withAnimation(.timingCurve(0.075, 0.82, 0.165, 1, duration: 0.167)) {
            presentation = value
        }
    }

    private func menuWidth(_ entries: [FluentContextMenuEntry]) -> CGFloat {
        var width: CGFloat = 140
        for entry in entries where !entry.isSeparator {
            var row = CGFloat(entry.title.count) * 14 + 16
            if entry.icon != nil { row += 22 }
            if entry.isCheckable { row += 26 }
            if let shortcut = entry.shortcut { row += 25 + CGFloat(shortcut.count) * 6 }
            width = max(width, row)
        }
        return min(340, width)
    }

    func installMonitor() {
        guard !installed else { return }
        installed = true
        log("monitor installed")
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown, .keyDown]) { event in
            let type = event.type
            let location = event.locationInWindow
            // AppKit 只允许对键盘事件读取 keyCode，鼠标事件会因此中断派发。
            let isEscape = type == .keyDown && event.keyCode == 53
            let modifiers = event.modifierFlags.rawValue
            let windowNumber = event.windowNumber
            let handled = MainActor.assumeIsolated {
                FluentContextMenuCenter.shared.handle(
                    type: type, location: location, isEscape: isEscape,
                    modifiers: modifiers, windowNumber: windowNumber)
            }
            return handled ? nil : event
        }
    }

    private func handle(type: NSEvent.EventType, location: CGPoint,
                        isEscape: Bool, modifiers: UInt, windowNumber: Int) -> Bool {
        switch type {
        case .rightMouseDown:
            return openContextMenu(at: location, windowNumber: windowNumber)
        case .leftMouseDown:
            if NSEvent.ModifierFlags(rawValue: modifiers).contains(.control) {
                return openContextMenu(at: location, windowNumber: windowNumber)
            }
            guard presentation != nil else { return false }
            if let menuBounds, menuBounds.contains(location) {
                return false
            }
            close()
            return true
        case .keyDown:
            guard presentation != nil else { return false }
            if isEscape {
                close()
                return true
            }
            return false
        default:
            return false
        }
    }

    private func openContextMenu(at location: CGPoint, windowNumber: Int) -> Bool {
        log("right-down window=\(windowNumber) root=\(rootWindowNumber) regions=\(regions.count)")
        FluentPopupCenter.shared.close()
        if presentation != nil, let menuBounds, menuBounds.contains(location) {
            return true
        }
        close()
        let window = NSApp.window(withWindowNumber: windowNumber)
        let entries: [FluentContextMenuEntry]
        if let region = region(at: location, window: window), let value = region.entries?() {
            entries = value
            log("hit region")
        } else if windowNumber == rootWindowNumber {
            entries = globalEntries()
            log("global fallback")
        } else {
            log("window mismatch")
            return false
        }
        var visible = entries
        while visible.first?.isSeparator == true { visible.removeFirst() }
        while visible.last?.isSeparator == true { visible.removeLast() }
        guard visible.contains(where: { !$0.isSeparator }) else { return false }
        present(visible, at: location)
        return true
    }

    private func log(_ message: String) {
        let line = "\(Date().timeIntervalSince1970) \(message)\n"
        let url = URL(fileURLWithPath: "/tmp/betterfi-contextmenu.log")
        guard let data = line.data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: url) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }

    private func region(at point: CGPoint, window: NSWindow?) -> FluentContextMenuRegion.RegionView? {
        guard let window else { return nil }
        regions.removeAll { $0.view == nil }
        var best: (view: FluentContextMenuRegion.RegionView, area: CGFloat)?
        for entry in regions {
            guard let view = entry.view, view.window === window, !view.isHiddenOrHasHiddenAncestor else { continue }
            let local = view.convert(point, from: nil)
            guard view.bounds.contains(local) else { continue }
            let area = view.bounds.width * view.bounds.height
            if best == nil || area < best!.area {
                best = (view, area)
            }
        }
        return best?.view
    }

    /// 临时分支的全局右键回退菜单：主窗口没有命中 XAML 菜单时也能验证弹出效果。
    private func globalEntries() -> [FluentContextMenuEntry] {
        [
            FluentContextMenuEntry(title: "全局右键菜单已生效", icon: "CheckmarkCircle24", isEnabled: false),
            .separator(),
            FluentContextMenuEntry(title: "普通菜单项", icon: "Add24"),
            FluentContextMenuEntry(title: "可勾选菜单项", icon: "Settings24",
                                   isCheckable: true, isChecked: true),
            FluentContextMenuEntry(title: "带快捷键的菜单项", icon: "Document24", shortcut: "⌘T"),
            .separator(),
            FluentContextMenuEntry(title: "禁用菜单项", icon: "Delete24", isEnabled: false)
        ]
    }
}

/// 将 XAML ContextMenu 所在区域登记为右键命中区，不参与鼠标事件命中。
struct FluentContextMenuRegion: NSViewRepresentable {
    let entries: @MainActor () -> [FluentContextMenuEntry]

    func makeNSView(context: Context) -> RegionView {
        let view = RegionView()
        view.entries = entries
        FluentContextMenuCenter.shared.register(view)
        return view
    }

    func updateNSView(_ view: RegionView, context: Context) {
        view.entries = entries
        FluentContextMenuCenter.shared.register(view)
    }

    final class RegionView: NSView {
        var entries: (@MainActor () -> [FluentContextMenuEntry])?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                FluentContextMenuCenter.shared.register(self)
            }
        }
    }
}

/// 标记 SwiftUI 根视图在窗口中的位置，用于把鼠标坐标换算到覆盖层坐标。
struct FluentContextMenuRootProbe: NSViewRepresentable {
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
            guard let window else { return }
            FluentContextMenuCenter.shared.updateRootFrame(convert(bounds, to: nil),
                                                           windowNumber: window.windowNumber)
        }
    }
}

/// 标记弹出菜单自身的窗口区域，用于区分菜单外的点击。
private struct FluentContextMenuBoundsProbe: NSViewRepresentable {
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
            FluentContextMenuCenter.shared.updateMenuBounds(convert(bounds, to: nil))
        }
    }
}

/// 主窗口顶层的右键菜单覆盖层，按鼠标位置弹出并在越界时翻转到另一侧。
struct FluentContextMenuHost: View {
    let theme: FluentTheme
    @ObservedObject private var center = FluentContextMenuCenter.shared

    var body: some View {
        GeometryReader { proxy in
            if let presentation = center.presentation {
                let frame = center.rootFrame.width > 0
                    ? center.rootFrame
                    : CGRect(origin: .zero, size: proxy.size)
                let localX = presentation.anchor.x - frame.minX
                let localY = frame.maxY - presentation.anchor.y
                let x = localX + presentation.width > proxy.size.width
                    ? max(0, localX - presentation.width)
                    : max(0, localX)
                let y = localY + presentation.estimatedHeight > proxy.size.height
                    ? max(0, localY - presentation.estimatedHeight)
                    : max(0, localY)
                FluentContextMenuView(presentation: presentation, theme: theme)
                    .id(presentation.id)
                    .offset(x: x, y: y)
                    .transition(.asymmetric(insertion: .offset(y: -90), removal: .identity))
            }
        }
        .allowsHitTesting(center.presentation != nil)
        .onAppear {
            center.installMonitor()
        }
    }
}

/// 与 WPF-UI ContextMenu 相同的 8px 圆角、Flyout 描边和 4px 菜单项圆角。
struct FluentContextMenuView: View {
    let presentation: FluentContextMenuCenter.Presentation
    let theme: FluentTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(presentation.entries) { entry in
                if entry.isSeparator {
                    Rectangle()
                        .fill(theme.divider)
                        .frame(height: 1)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                } else {
                    FluentContextMenuRow(entry: entry, theme: theme)
                }
            }
        }
        .padding(.vertical, 3)
        .frame(width: presentation.width, alignment: .leading)
        .background(theme.flyout, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(theme.flyoutStroke, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.135), radius: 10, y: 5)
        .background { FluentContextMenuBoundsProbe() }
        .accessibilityElement(children: .contain)
    }
}

private struct FluentContextMenuRow: View {
    let entry: FluentContextMenuEntry
    let theme: FluentTheme

    var body: some View {
        Button {
            FluentContextMenuCenter.shared.close()
            entry.action?()
        } label: {
            HStack(spacing: 0) {
                if entry.isCheckable {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(theme.controlAlt)
                        .frame(width: 20, height: 20)
                        .overlay {
                            if entry.isChecked {
                                FluentIcon(symbol: "Checkmark48", size: 16)
                            }
                        }
                        .padding(.trailing, 6)
                }
                if let icon = entry.icon {
                    FluentIcon(symbol: icon, size: 16)
                        .padding(.trailing, 6)
                }
                Text(entry.title)
                    .font(fluentFont())
                    .lineLimit(1)
                Spacer(minLength: 25)
                if let shortcut = entry.shortcut {
                    Text(shortcut)
                        .font(fluentFont(11))
                        .foregroundStyle(theme.disabledText)
                }
            }
            .foregroundStyle(entry.isEnabled ? theme.text : theme.disabledText)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(minHeight: 31)
        }
        .buttonStyle(FluentButtonStyle(appearance: .navigation))
        .padding(.horizontal, 4)
        .padding(.vertical, 1)
        .disabled(!entry.isEnabled)
    }
}
