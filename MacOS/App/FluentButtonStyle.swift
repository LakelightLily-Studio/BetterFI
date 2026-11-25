import SwiftUI

/// 用 SwiftUI 的按钮语义绘制 Fluent 的普通、强调和无边框状态。
struct FluentButtonStyle: ButtonStyle {
    enum Appearance { case standard, accent, chrome, navigation, transparent, close, choice, card }
    var appearance: Appearance = .standard
    var selected = false
    var insets: EdgeInsets? = nil
    var radius: CGFloat? = nil
    var minWidth: CGFloat? = nil
    var width: CGFloat? = nil
    var height: CGFloat? = nil
    var showsDisabledAccent = false
    var cardFill: Color? = nil

    func makeBody(configuration: Configuration) -> some View {
        Surface(configuration: configuration, style: self)
    }

    private struct Surface: View {
        let configuration: Configuration
        let style: FluentButtonStyle
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.isFocused) private var isFocused
        @State private var hovered = false

        private var theme: FluentTheme { FluentTheme(dark: colorScheme == .dark) }
        private var drawsBorder: Bool {
            style.appearance == .standard || style.appearance == .accent ||
                style.appearance == .choice || style.appearance == .card
        }

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: style.radius ?? radius)
            configuration.label
                .padding(style.insets ?? defaultInsets)
                .frame(maxHeight: style.appearance == .choice ? .infinity : nil)
                .frame(minHeight: drawsBorder && style.height == nil ? 32 : nil)
                .frame(minWidth: style.minWidth)
                .frame(width: style.width, height: style.height)
                .foregroundStyle(foreground)
                .background {
                    if style.appearance == .card && style.cardFill == nil {
                        FluentCardBackground(theme: theme, hovered: isEnabled && hovered)
                            .clipShape(shape)
                            .overlay {
                                if configuration.isPressed {
                                    shape.fill(theme.pressed).allowsHitTesting(false)
                                }
                            }
                    } else {
                        shape.fill(background)
                    }
                }
                .overlay {
                    if isFocused {
                        FluentFocusBorder(shape: shape, color: theme.keyboardFocus, lineWidth: 1)
                            .padding(-1)
                    } else {
                        border(shape)
                    }
                }
                .contentShape(shape)
                .onHover { hovered = $0 }
                .opacity(style.appearance == .choice && !isEnabled ? 0.45 : 1)
        }

        /// WPF-UI 的按钮模板只在 Secondary 与 Choice 外观中显示 1 像素边框。
        private var defaultInsets: EdgeInsets {
            switch style.appearance {
            case .standard, .accent, .transparent:
                return EdgeInsets(top: 5, leading: 11, bottom: 6, trailing: 11)
            case .choice:
                return EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)
            case .card:
                return EdgeInsets(top: 16, leading: 14, bottom: 16, trailing: 14)
            case .chrome, .navigation, .close:
                return EdgeInsets()
            }
        }

        private var radius: CGFloat {
            switch style.appearance {
            case .chrome, .close: 0
            case .navigation: 4
            case .choice: 8
            case .standard, .accent, .transparent, .card: 6
            }
        }

        private var foreground: Color {
            guard isEnabled else {
                return style.appearance == .choice ? theme.text : theme.disabledText
            }
            if style.appearance == .chrome { return theme.text }
            if style.appearance == .close { return hovered ? .white : theme.text }
            if style.appearance == .accent { return configuration.isPressed ? theme.onAccentPressed : theme.onAccent }
            return configuration.isPressed ? theme.secondary : theme.text
        }

        private var background: Color {
            guard isEnabled else {
                if style.appearance == .accent && style.showsDisabledAccent { return theme.accent.opacity(0.50) }
                if style.appearance == .choice { return theme.card }
                return drawsBorder ? theme.controlDisabled : .clear
            }
            switch style.appearance {
            case .accent: return configuration.isPressed ? theme.accentPressed : hovered ? theme.accentHover : theme.accent
            case .close: return hovered ? theme.color(configuration.isPressed ? 0xB20A1B : 0xC42B1C) : .clear
            case .standard: return configuration.isPressed ? theme.controlPressed : hovered ? theme.controlHover : theme.control
            case .transparent:
                return configuration.isPressed ? theme.controlPressed : hovered ? theme.controlHover : .clear
            case .choice:
                if style.selected { return theme.accent.opacity(0.08) }
                return configuration.isPressed ? theme.controlPressed : hovered ? theme.controlHover : theme.card
            case .card:
                return configuration.isPressed ? theme.controlPressed : hovered ? theme.controlHover : style.cardFill ?? theme.card
            case .chrome: return hovered ? theme.captionHover : .clear
            case .navigation: return configuration.isPressed ? theme.pressed : hovered || style.selected ? theme.hover : .clear
            }
        }

        @ViewBuilder private func border(_ shape: RoundedRectangle) -> some View {
            switch style.appearance {
            case .standard:
                if configuration.isPressed || !isEnabled {
                    shape.strokeBorder(theme.controlStroke, lineWidth: 1).allowsHitTesting(false)
                } else {
                    FluentElevationBorder(shape: shape, top: theme.elevationTop, bottom: theme.elevationBottom)
                }
            case .accent:
                if !isEnabled {
                    shape.strokeBorder(theme.controlStroke, lineWidth: 1).allowsHitTesting(false)
                } else if configuration.isPressed {
                    shape.strokeBorder(.clear, lineWidth: 1).allowsHitTesting(false)
                } else {
                    FluentElevationBorder(shape: shape, top: theme.accentBorderTop, bottom: theme.accentBorderBottom)
                }
            case .choice:
                let stroke = style.selected || isFocused ? theme.accent : theme.stroke
                shape.strokeBorder(stroke, lineWidth: 1).allowsHitTesting(false)
            case .card:
                if configuration.isPressed || !isEnabled {
                    shape.strokeBorder(theme.controlStroke, lineWidth: 1).allowsHitTesting(false)
                } else if hovered {
                    FluentElevationBorder(shape: shape, top: theme.elevationTop, bottom: theme.elevationBottom)
                } else {
                    shape.strokeBorder(theme.stroke, lineWidth: 1).allowsHitTesting(false)
                }
            case .chrome, .navigation, .transparent, .close:
                EmptyView()
            }
        }
    }
}
