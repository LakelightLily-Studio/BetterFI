import SwiftUI

/// 用 SwiftUI 的按钮语义绘制 Fluent 的普通、强调和无边框状态。
struct FluentButtonStyle: ButtonStyle {
    enum Appearance { case standard, accent, chrome, navigation, close, choice }
    var appearance: Appearance = .standard
    var selected = false
    var insets: EdgeInsets? = nil
    var radius: CGFloat? = nil
    var minWidth: CGFloat? = nil
    var width: CGFloat? = nil
    var height: CGFloat? = nil
    var showsDisabledAccent = false

    func makeBody(configuration: Configuration) -> some View {
        Surface(configuration: configuration, style: self)
    }

    private struct Surface: View {
        let configuration: Configuration
        let style: FluentButtonStyle
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.isFocused) private var isFocused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var hovered = false

        private var theme: FluentTheme { FluentTheme(dark: colorScheme == .dark) }
        private var drawsBorder: Bool { style.appearance == .standard || style.appearance == .accent || style.appearance == .choice }

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: style.radius ?? radius)
            configuration.label
                .padding(style.insets ?? (drawsBorder
                    ? EdgeInsets(top: 5, leading: 11, bottom: 6, trailing: 11)
                    : EdgeInsets()))
                .frame(minHeight: drawsBorder && style.height == nil ? 32 : nil)
                .frame(minWidth: style.minWidth)
                .frame(width: style.width, height: style.height)
                .foregroundStyle(foreground)
                .background(background, in: shape)
                .overlay {
                    if isFocused {
                        shape.strokeBorder(style.appearance == .choice ? theme.accent : theme.secondary, lineWidth: 2).allowsHitTesting(false)
                    } else if drawsBorder {
                        shape.strokeBorder(style.appearance == .choice && style.selected ? theme.accent : theme.strongStroke, lineWidth: 1).allowsHitTesting(false)
                    }
                }
                .contentShape(shape)
                .onHover { hovered = $0 }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.083), value: hovered)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.083), value: configuration.isPressed)
        }

        private var radius: CGFloat {
            switch style.appearance {
            case .chrome, .close: 0
            case .navigation: 4
            case .choice: 8
            case .standard, .accent: 6
            }
        }

        private var foreground: Color {
            guard isEnabled else { return theme.text.opacity(0.36) }
            if style.appearance == .accent { return theme.onAccent.opacity(configuration.isPressed ? 0.65 : 1) }
            if style.appearance == .close && hovered { return .white }
            return configuration.isPressed ? theme.secondary : theme.text
        }

        private var background: Color {
            guard isEnabled else {
                if style.appearance == .accent && style.showsDisabledAccent { return theme.accent.opacity(0.50) }
                return drawsBorder ? theme.control.opacity(0.36) : .clear
            }
            switch style.appearance {
            case .accent: return theme.accent.opacity(configuration.isPressed ? 0.8 : hovered ? 0.9 : 1)
            case .close: return hovered ? theme.color(configuration.isPressed ? 0xB20A1B : 0xC42B1C) : .clear
            case .standard: return configuration.isPressed ? theme.control.opacity(0.55) : hovered ? theme.control.opacity(0.82) : theme.control
            case .choice:
                if style.selected { return theme.accent.opacity(0.08) }
                return configuration.isPressed ? theme.pressed : hovered ? theme.hover : theme.card
            case .chrome, .navigation: return configuration.isPressed ? theme.pressed : hovered || style.selected ? theme.hover : .clear
            }
        }
    }
}
