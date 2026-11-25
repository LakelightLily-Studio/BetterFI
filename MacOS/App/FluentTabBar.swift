import SwiftUI

/// 原版 TabControl 的统一页签栏。默认样式来自 WPF-UI，记录页保留页面自定义下划线。
struct FluentTabBar: View {
    enum Style { case standard, underline, original }

    let titles: [String]
    let selectedIndex: Int
    let theme: FluentTheme
    var style: Style = .standard
    let select: (Int) -> Void
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion

    var body: some View {
        switch style {
        case .standard: standardBar
        case .underline: underlineBar
        case .original: originalBar
        }
    }

    private var standardBar: some View {
        HStack(spacing: 0) {
            ForEach(Array(titles.enumerated()), id: \.offset) { index, title in
                let selected = index == selectedIndex
                Button {
                    select(index)
                } label: {
                    Text(title)
                        .font(fluentFont())
                        .fixedSize()
                        .foregroundStyle(theme.text)
                        .padding(.horizontal, 6)
                        .frame(minHeight: 36, alignment: .leading)
                }
                .buttonStyle(.plain)
                .background(selected ? theme.tabSelected : .clear,
                            in: UnevenRoundedRectangle(topLeadingRadius: 8, bottomLeadingRadius: 0,
                                                       bottomTrailingRadius: 0, topTrailingRadius: 8))
                .overlay {
                    if selected {
                        TabHeaderBorder().stroke(theme.tabBorder, lineWidth: 1)
                    }
                }
                .zIndex(selected ? 100 : 0)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .background(alignment: .bottom) {
            Rectangle().fill(theme.tabBorder).frame(height: 1)
                .accessibilityHidden(true)
        }
    }

    private var underlineBar: some View {
        HStack(spacing: 0) {
            ForEach(Array(titles.enumerated()), id: \.offset) { index, title in
                Button {
                    select(index)
                } label: {
                    Text(title)
                        .font(fluentFont())
                        .fixedSize()
                        .foregroundStyle(theme.text)
                        .padding(.bottom, 9)
                        .overlay(alignment: .bottom) {
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(theme.accent)
                                .frame(height: 3)
                                .opacity(index == selectedIndex ? 1 : 0)
                        }
                        .padding(.horizontal, 6)
                        .frame(minHeight: 38, alignment: .center)
                }
                .buttonStyle(.plain)
                .background(index == selectedIndex ? theme.tabSelected : .clear,
                            in: UnevenRoundedRectangle(topLeadingRadius: 8, bottomLeadingRadius: 0,
                                                       bottomTrailingRadius: 0, topTrailingRadius: 8))
                .overlay {
                    if index == selectedIndex {
                        TabHeaderBorder().stroke(theme.tabBorder, lineWidth: 1)
                    }
                }
                .accessibilityAddTraits(index == selectedIndex ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .background(alignment: .bottom) {
            Rectangle()
                .fill(theme.controlStroke)
                .frame(height: 1)
                .accessibilityHidden(true)
        }
    }

    /// fix1124 原先的共享滑动下划线页签，用于黑/白名单配置窗口。
    private var originalBar: some View {
        HStack(spacing: 0) {
            ForEach(Array(titles.enumerated()), id: \.offset) { index, title in
                Button {
                    select(index)
                } label: {
                    Text(title)
                        .fixedSize()
                        .foregroundStyle(index == selectedIndex ? theme.text : theme.secondary)
                        .anchorPreference(key: OriginalTabTitleBoundsKey.self, value: .bounds) {
                            [index: $0]
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 40)
                }
                .buttonStyle(FluentButtonStyle(appearance: .navigation))
                .accessibilityAddTraits(index == selectedIndex ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .background(alignment: .bottom) {
            Rectangle()
                .fill(theme.divider)
                .frame(height: 1)
                .accessibilityHidden(true)
        }
        .overlayPreferenceValue(OriginalTabTitleBoundsKey.self) { anchors in
            GeometryReader { proxy in
                if let anchor = anchors[selectedIndex] {
                    let bounds = proxy[anchor]
                    Capsule()
                        .fill(theme.accent)
                        .frame(width: bounds.width, height: 3)
                        .offset(x: bounds.minX, y: proxy.size.height - 3)
                }
            }
            .allowsHitTesting(false)
        }
        .animation(accessibilityReduceMotion ? nil : .easeInOut(duration: 0.18), value: selectedIndex)
    }
}
/// TabItem 只绘制上、左、右三条 1 像素边，底边与内容区合并。
private struct TabHeaderBorder: Shape {
    func path(in rect: CGRect) -> Path {
        let radius: CGFloat = 8
        let inset = min(radius, rect.width / 2, rect.height)
        return Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + inset))
            path.addQuadCurve(to: CGPoint(x: rect.minX + inset, y: rect.minY),
                              control: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX - inset, y: rect.minY))
            path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + inset),
                              control: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        }
    }
}

/// 收集原始页签文字在布局中的横向边界。
private struct OriginalTabTitleBoundsKey: PreferenceKey {
    static let defaultValue: [Int: Anchor<CGRect>] = [:]

    static func reduce(value: inout [Int: Anchor<CGRect>],
                       nextValue: () -> [Int: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}
