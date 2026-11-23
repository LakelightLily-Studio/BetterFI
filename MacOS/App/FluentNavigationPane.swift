import SwiftUI

/// 菜单分组、标题和图标均取自 MainWindow.xaml。
struct FluentNavigationPane: View {
    let source: XamlElement
    @Binding var selection: String
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isOpen = true
    @State private var expanded: Set<Int> = []

    private var menu: [XamlElement] { source.property("MenuItems")?.content ?? [] }
    private var footer: [XamlElement] { source.property("FooterMenuItems")?.content ?? [] }

    var body: some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.167)) { isOpen.toggle() }
            } label: {
                FluentIcon(symbol: "LineHorizontal320", size: 20).frame(width: 40, height: 36)
            }
            .buttonStyle(FluentButtonStyle(appearance: .navigation))
            .accessibilityLabel(isOpen ? "折叠导航" : "展开导航")
            .padding(.leading, 4)
            .padding(.bottom, 5)
            .frame(maxWidth: .infinity, alignment: .leading)

            ScrollView {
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
            .scrollIndicators(.never)

            VStack(spacing: 0) {
                ForEach(footer, id: \.id) { row($0) }
            }
        }
        .padding(.bottom, 4)
        .frame(width: isOpen ? CGFloat(Double(source["OpenPaneLength"] ?? "") ?? 160) + 8 : 48)
        .overlayPreferenceValue(NavigationIndicatorAnchors.self) { anchors in
            GeometryReader { geometry in
                if let target = activeAnchor(in: anchors), let anchor = anchors[target] {
                    let frame = geometry[anchor]
                    let inFooter = footer.map(\.id).contains(target)
                    RoundedRectangle(cornerRadius: 2)
                        .fill(FluentTheme(dark: colorScheme == .dark).accent)
                        .frame(width: 3, height: 16)
                        .position(x: frame.minX + 1.5, y: frame.midY)
                        .animation(reduceMotion ? nil : .timingCurve(0.18, 0.48, 0.24, 1, duration: 0.28), value: target)
                        .id(inFooter)
                        .transition(.scale(scale: 0.6, anchor: .center).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.28), value: selection)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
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
            HStack(spacing: 12) {
                FluentIcon(symbol: symbol, size: 16, filled: isSelected).frame(width: 16)
                if isOpen {
                    Text(label).font(fluentFont(14)).lineLimit(1)
                    Spacer(minLength: 0)
                    if !group.isEmpty {
                        FluentIcon(symbol: "ChevronDown12", size: 12)
                            .rotationEffect(.degrees(isExpanded ? 180 : 0))
                    }
                }
            }
            .padding(.leading, isOpen ? CGFloat(12 + level * 16) : 12)
            .padding(.trailing, isOpen ? 10 : 0)
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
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
