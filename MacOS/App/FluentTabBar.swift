import SwiftUI

/// 原版 TabControl 的统一页签栏，使用共享底线和滑动选中条。
struct FluentTabBar: View {
    let titles: [String]
    let selectedIndex: Int
    let theme: FluentTheme
    let select: (Int) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(titles.enumerated()), id: \.offset) { index, title in
                Button {
                    select(index)
                } label: {
                    Text(title)
                        .fixedSize()
                        .foregroundStyle(index == selectedIndex ? theme.text : theme.secondary)
                        .anchorPreference(key: TabTitleBoundsKey.self, value: .bounds) {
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
                .fill(theme.strongStroke)
                .frame(height: 1)
                .accessibilityHidden(true)
        }
        .overlayPreferenceValue(TabTitleBoundsKey.self) { anchors in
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
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: selectedIndex)
    }
}

/// 收集每个页签文字在实际布局中的横向边界。
private struct TabTitleBoundsKey: PreferenceKey {
    static let defaultValue: [Int: Anchor<CGRect>] = [:]

    static func reduce(value: inout [Int: Anchor<CGRect>],
                       nextValue: () -> [Int: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}
