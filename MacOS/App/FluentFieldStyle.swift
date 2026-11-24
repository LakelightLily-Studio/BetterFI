import SwiftUI

/// 输入文本保留系统的编辑、键盘和输入法能力，边框由 Fluent 样式绘制。
struct FluentFieldStyle: ViewModifier {
    var multiline = false
    var minimumHeight: CGFloat = 32
    var focus: FocusState<Bool>.Binding?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @FocusState private var internalFocus: Bool
    @State private var hovered = false

    func body(content: Content) -> some View {
        let theme = FluentTheme(dark: colorScheme == .dark)
        let shape = RoundedRectangle(cornerRadius: 6)
        let focused = focus?.wrappedValue ?? internalFocus
        let fill = !isEnabled ? theme.controlDisabled
            : focused ? theme.inputActive
            : hovered ? theme.controlHover : theme.control
        content
            .textFieldStyle(.plain)
            .focused(focus ?? $internalFocus)
            .focusEffectDisabled()
            .foregroundStyle(isEnabled ? theme.text : theme.disabledText)
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 7)
            .frame(minHeight: minimumHeight)
            .background(fill, in: shape)
            .overlay {
                if !isEnabled {
                    shape.strokeBorder(theme.controlStroke, lineWidth: 1).allowsHitTesting(false)
                } else {
                    FluentElevationBorder(shape: shape, top: theme.elevationTop, bottom: theme.elevationBottom)
                }
            }
            .overlay(alignment: .bottom) {
                FluentBottomBorder(shape: shape, color: focused ? theme.accent : theme.controlStroke,
                                   thickness: focused ? 2 : 1)
            }
            .clipShape(shape)
            .onHover { hovered = $0 }
    }
}
