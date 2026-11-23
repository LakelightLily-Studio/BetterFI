import SwiftUI

/// 菜单分组、标题和图标均取自与实际运行界面一致的 Windows 主线源码。
struct FluentNavigationPane: View {
    let source: XamlElement
    @Binding var selection: String
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isOpen = true
    @State private var expanded: Set<Int>

    private let itemHeight: CGFloat = 40
    private let viewportAnchor = -1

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
                VStack(spacing: 0) {
                    ForEach(menu, id: \.id) { item in
                        let nested = item.property("MenuItems")?.content ?? []
                        row(item, group: nested)
                        if expanded.contains(item.id) {
                            ForEach(nested, id: \.id) { child in
                                row(child, level: 1).transition(.opacity.combined(with: .offset(y: -4)))
                            }
                        }
                    }
                }
            }
            .anchorPreference(key: NavigationIndicatorAnchors.self, value: .bounds) { [viewportAnchor: $0] }

            VStack(spacing: 0) {
                ForEach(footer, id: \.id) { row($0) }
            }
        }
        .padding(.bottom, 4)
        .frame(width: isOpen ? CGFloat(Double(source["OpenPaneLength"] ?? "") ?? 160) + 8 : 48)
        .overlayPreferenceValue(NavigationIndicatorAnchors.self) { anchors in
            GeometryReader { geometry in
                let target = activeAnchor(in: anchors).flatMap { id -> FluentSelectionIndicator.Target? in
                    guard let anchor = anchors[id] else { return nil }
                    let frame = geometry[anchor]
                    let inFooter = footer.contains { $0.id == id }
                    if !inFooter, let viewport = anchors[viewportAnchor],
                       !geometry[viewport].contains(CGPoint(x: frame.midX, y: frame.midY)) { return nil }
                    let nested = menu.contains { $0.property("MenuItems")?.content.contains { $0.id == id } == true }
                    return FluentSelectionIndicator.Target(
                        id: id, center: CGPoint(x: frame.minX + (nested && isOpen ? 32.5 : 2.5), y: frame.midY),
                        footer: inFooter)
                }
                FluentSelectionIndicator(target: target, accent: FluentTheme(dark: colorScheme == .dark).accent)
            }
            .allowsHitTesting(false)
        }
        .clipped()
    }

    private func activeAnchor(in anchors: [Int: Anchor<CGRect>]) -> Int? {
        for item in menu + footer {
            if page(item) == selection { return item.id }
            if let child = item.property("MenuItems")?.content.first(where: { page($0) == selection }) {
                return anchors[child.id] == nil ? item.id : child.id
            }
        }
        return nil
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
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.167)) {
                    if expanded.remove(item.id) == nil { expanded.insert(item.id) }
                }
            }
        } label: {
            HStack(spacing: 0) {
                if isOpen && level == 1 {
                    FluentIcon(symbol: symbol, size: 18, filled: isSelected)
                        .padding(.leading, 39)
                        .padding(.trailing, 13)
                } else {
                    FluentIcon(symbol: symbol, size: 16, filled: isSelected)
                        .frame(width: 40)
                        .offset(x: isOpen ? -0.5 : 0)
                }
                if isOpen {
                    Text(label).font(fluentFont(14)).lineLimit(1)
                    Spacer(minLength: 0)
                    if !group.isEmpty {
                        FluentIcon(symbol: "ChevronDown12", size: 12)
                            .rotationEffect(.degrees(isExpanded ? 180 : 0))
                            .padding(.horizontal, 8)
                    }
                }
            }
            .padding(.leading, isOpen ? 1 : 0)
            .frame(maxWidth: .infinity, minHeight: itemHeight, alignment: .leading)
        }
        .buttonStyle(FluentButtonStyle(appearance: .navigation, selected: isSelected))
        .accessibilityLabel(label)
        .accessibilityValue(group.isEmpty ? "" : isExpanded ? "已展开" : "已折叠")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help(isOpen ? "" : label)
        .anchorPreference(key: NavigationIndicatorAnchors.self, value: .bounds) { [item.id: $0] }
        .padding(.horizontal, 4)
    }
}

private struct NavigationIndicatorAnchors: PreferenceKey {
    static var defaultValue: [Int: Anchor<CGRect>] { [:] }

    static func reduce(value: inout [Int: Anchor<CGRect>], nextValue: () -> [Int: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}
