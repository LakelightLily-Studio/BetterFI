import SwiftUI

/// 输入文本保留系统的编辑、键盘和输入法能力，边框由 Fluent 样式绘制。
struct FluentFieldStyle: ViewModifier {
    var multiline = false
    var minimumHeight: CGFloat = 32

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        let theme = FluentTheme(dark: colorScheme == .dark)
        let shape = RoundedRectangle(cornerRadius: 6)
        content
            .textFieldStyle(.plain)
            .focused($focused)
            .focusEffectDisabled()
            .padding(.horizontal, 10)
            .padding(.vertical, multiline ? 7 : 4)
            .frame(minHeight: minimumHeight)
            .background(theme.control, in: shape)
            .overlay { shape.strokeBorder(theme.strongStroke, lineWidth: 1).allowsHitTesting(false) }
            .overlay(alignment: .bottom) {
                UnevenRoundedRectangle(bottomLeadingRadius: 6, bottomTrailingRadius: 6)
                    .fill(focused ? theme.accent : theme.secondary.opacity(0.42))
                    .frame(height: focused ? 2 : 1)
                    .padding(.horizontal, 2)
                    .allowsHitTesting(false)
            }
            .clipShape(shape)
            .opacity(isEnabled ? 1 : 0.50)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.083), value: focused)
    }
}
