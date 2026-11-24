import SwiftUI

/// 菜单分组、标题和图标均取自与实际运行界面一致的 Windows 主线源码。
struct FluentNavigationPane: View {
    let source: XamlElement
    @Binding var selection: String
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isOpen = true
    @State private var expanded: Set<Int>
    @State private var rowFrames: [Int: CGRect] = [:]
    @State private var viewport: CGRect = .null
    @State private var indicatorMotion: FluentSelectionIndicator.Motion?
    @Namespace private var navigationCoordinates

    private let itemHeight: CGFloat = 40
    private let itemSpacing: CGFloat = 2

    init(source: XamlElement, selection: Binding<String>) {
        self.source = source
        _selection = selection
        let groups = source.property("MenuItems")?.content.filter {
            !($0.property("MenuItems")?.content.isEmpty ?? true)
        } ?? []
        _expanded = State(initialValue: Set(groups.map(\.id)))
    }

    private var menu: [XamlElement] { source.property("MenuItems")?.content ?? [] }
    private var footer: [XamlElement] { source.property("FooterMenuItems")?.content ?? [] }

    var body: some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.167)) { isOpen.toggle() }
            } label: {
                FluentIcon(symbol: "LineHorizontal320", size: 20).frame(width: 40, height: itemHeight)
            }
            .buttonStyle(FluentButtonStyle(appearance: .navigation))
            .accessibilityLabel(isOpen ? "折叠导航" : "展开导航")
            .padding(.leading, 4)
            .padding(.bottom, 5)
            .frame(maxWidth: .infinity, alignment: .leading)

            FluentScrollView {
                VStack(spacing: itemSpacing) {
                    ForEach(menu, id: \.id) { item in
                        let nested = item.property("MenuItems")?.content ?? []
                        row(item, group: nested)
                        if expanded.contains(item.id) {
                            ForEach(nested, id: \.id) { child in
                        row(child, level: 1).transition(.opacity)
                            }
                        }
                    }
                }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(navigationCoordinates)) }
                action: { viewport = $0 }

            VStack(spacing: itemSpacing) {
                ForEach(footer, id: \.id) { row($0) }
            }
        }
        .padding(.bottom, 4)
        .frame(width: isOpen ? CGFloat(Double(source["OpenPaneLength"] ?? "") ?? 160) + 8 : 48)
        .coordinateSpace(name: navigationCoordinates)
        .overlay {
            if let indicatorMotion, animatesIndicator {
                FluentSelectionIndicator(motion: indicatorMotion, accent: indicatorColor)
            }
        }
        .clipped()
        .onChange(of: indicatorTarget, updateIndicator)
        .task(id: indicatorMotion?.started) {
            guard let motion = indicatorMotion else { return }
            do { try await Task.sleep(for: .seconds(motion.duration)) } catch { return }
            if indicatorMotion?.started == motion.started { indicatorMotion = nil }
        }
    }

    private var indicatorColor: Color {
        let theme = FluentTheme(dark: colorScheme == .dark)
        return theme.dark ? theme.color(0x69B0F9) : theme.accent
    }

    private var animatesIndicator: Bool {
        guard !reduceMotion, let indicatorMotion, let target = indicatorTarget else { return false }
        return indicatorMotion.target == target
    }

    private var indicatorTarget: FluentSelectionIndicator.Target? {
        for item in menu + footer {
            if page(item) == selection { return target(item, level: 0) }
            if let child = item.property("MenuItems")?.content.first(where: { page($0) == selection }) {
                return expanded.contains(item.id) ? target(child, level: 1) : target(item, level: 0)
            }
        }
        return nil
    }

    private func target(_ item: XamlElement, level: Int) -> FluentSelectionIndicator.Target? {
        guard let frame = rowFrames[item.id], !frame.isEmpty else { return nil }
        let inFooter = footer.contains { $0.id == item.id }
        guard inFooter || viewport.contains(CGPoint(x: frame.midX, y: frame.midY)) else { return nil }
        return FluentSelectionIndicator.Target(
            id: item.id, center: CGPoint(x: frame.minX + indicatorInset(level) + 1.5, y: frame.midY), footer: inFooter)
    }

    private func indicatorInset(_ level: Int) -> CGFloat { isOpen && level == 1 ? 31 : 1 }

    private func updateIndicator(_ old: FluentSelectionIndicator.Target?, _ new: FluentSelectionIndicator.Target?) {
        guard !reduceMotion, let old, let new, old.id != new.id else {
            indicatorMotion = nil
            return
        }
        let now = Date.now
        let departure = indicatorMotion?.frame(at: now) ?? FluentSelectionIndicator.Frame(center: old.center)
        indicatorMotion = FluentSelectionIndicator.Motion(
            departure: departure, target: new, started: now,
            detached: old.footer || new.footer || abs(departure.center.x - new.center.x) >= 0.5)
    }

    private func page(_ item: XamlElement) -> String? {
        XamlElement.markup(item["TargetPageType"])?.value.split(separator: ":").last.map(String.init)
    }

    private func row(_ item: XamlElement, group: [XamlElement] = [], level: Int = 0) -> some View {
        let label = XamlElement.display(item["Content"]) ?? ""
        let symbol = item.property("Icon")?.content.first?["Symbol"] ?? ""
        let isSelected = page(item) == selection ||
            (!expanded.contains(item.id) && group.contains { page($0) == selection })
        let isExpanded = expanded.contains(item.id)
        return Button {
            if let page = page(item) {
                selection = page
            } else {
                withAnimation(reduceMotion ? nil : .linear(duration: 0.167)) {
                    if expanded.remove(item.id) == nil { expanded.insert(item.id) }
                }
            }
        } label: {
            HStack(spacing: 0) {
                if isOpen && level == 1 {
                    FluentIcon(symbol: symbol, size: 18, filled: isSelected)
                        .padding(.leading, 36)
                        .padding(.trailing, 3)
                } else {
                    FluentIcon(symbol: symbol, size: 16, filled: isSelected)
                        .frame(width: 40)
                        .offset(x: isOpen ? -0.5 : 0)
                }
                if isOpen {
                    Text(label).font(fluentFont(14)).lineLimit(1)
                        .padding(.leading, level == 1 ? 10 : 0)
                    Spacer(minLength: 0)
                    if !group.isEmpty {
                        FluentIcon(symbol: "ChevronDown24", size: 12)
                            .rotationEffect(.degrees(isExpanded ? -180 : 0))
                            .frame(width: 40)
                    }
                }
            }
            .padding(.leading, isOpen ? 1 : 0)
            .frame(maxWidth: .infinity, minHeight: itemHeight, alignment: .leading)
        }
        .buttonStyle(FluentButtonStyle(appearance: .navigation, selected: isSelected,
                                       radius: level == 0 ? 6 : 4))
        .accessibilityLabel(label)
        .accessibilityValue(group.isEmpty ? "" : isExpanded ? "已展开" : "已折叠")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help(isOpen ? "" : label)
        .overlay(alignment: .leading) {
            // 静止时跟随按钮绘制，滚动容器暂时无法报告坐标也会显示。
            if isSelected && !animatesIndicator {
                RoundedRectangle(cornerRadius: 2)
                    .fill(indicatorColor)
                    .frame(width: 3, height: 16)
                    .padding(.leading, indicatorInset(level))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(navigationCoordinates)) }
            action: { rowFrames[item.id] = $0 }
        .onDisappear { rowFrames.removeValue(forKey: item.id) }
        .padding(.horizontal, 4)
    }
}
