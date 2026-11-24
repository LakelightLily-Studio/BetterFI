import SwiftUI

/// 对照 WPF-UI 的 40×20 轨道、12 点滑块和 167 毫秒动画绘制开关。
struct FluentToggleStyle: ToggleStyle {
    enum Shape { case track, check, radio }
    var shape: Shape = .track

    func makeBody(configuration: Configuration) -> some View {
        Control(configuration: configuration, shape: shape)
    }

    private struct Control: View {
        let configuration: Configuration
        let shape: Shape
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.isEnabled) private var enabled
        @State private var hovered = false
        @State private var pressed = false
        @State private var reveal: CGFloat

        init(configuration: Configuration, shape: Shape) {
            self.configuration = configuration
            self.shape = shape
            _reveal = State(initialValue: configuration.isOn ? 1 : 0)
        }

        private var theme: FluentTheme { FluentTheme(dark: colorScheme == .dark) }
        private var selected: Bool { configuration.isOn }

        var body: some View {
            Button {
                withAnimation(reduceMotion ? nil : .linear(duration: 0.167)) {
                    configuration.isOn.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    indicator.frame(minHeight: 20)
                    configuration.label
                }
                .foregroundStyle(enabled ? theme.text : theme.disabledText)
                .padding(.horizontal, shape == .check ? 11 : 0)
                .padding(.top, shape == .check ? 5 : 0)
                .padding(.bottom, shape == .check ? 6 : 0)
                .frame(minHeight: shape == .track ? nil : 32, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressReportingButtonStyle(pressed: $pressed))
            .onHover { hovered = $0 }
            .onChange(of: selected) { _, value in
                withAnimation(reduceMotion ? nil : .timingCurve(0.215, 0.61, 0.355, 1, duration: 0.25)) {
                    reveal = value ? 1 : 0
                }
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityValue(selected ? "开启" : "关闭")
        }

        @ViewBuilder private var indicator: some View {
            switch shape {
            case .track: track
            case .check: checkbox
            case .radio: radio
            }
        }

        /// ToggleSwitch 的矩形与滑块尺寸、位移逐项取自 WPF-UI 模板。
        private var track: some View {
            let knobWidth: CGFloat = pressed ? 17 : hovered ? 14 : 12
            let kind: KnobKind = !enabled ? .disabled : selected ? .on : .off
            let fill: Color
            let stroke: Color
            switch (enabled, selected) {
            case (false, true):
                fill = theme.accentDisabled
                stroke = .clear
            case (false, false):
                fill = .clear
                stroke = theme.strongStrokeDisabled
            case (true, true):
                fill = pressed ? theme.accentPressed : hovered ? theme.accentHover : theme.accent
                stroke = .clear
            case (true, false):
                fill = pressed ? theme.controlAltPressed : hovered ? theme.controlAltHover : theme.controlAlt
                stroke = theme.strongStroke
            }
            return Capsule()
                .fill(fill)
                .overlay { Capsule().strokeBorder(stroke, lineWidth: 1) }
                .overlay(alignment: .leading) {
                    Circle()
                        .fill(knobColor(kind))
                        .frame(width: knobWidth, height: knobWidth)
                        .offset(x: knobOrigin(knobWidth))
                }
                .frame(width: 40, height: 20)
                .animation(reduceMotion ? nil : .linear(duration: 0.167), value: selected)
        }

        private enum KnobKind { case on, off, disabled }

        private func knobColor(_ kind: KnobKind) -> Color {
            switch kind {
            case .on: return theme.onAccent
            case .off: return theme.secondary
            case .disabled: return selected ? theme.onAccentDisabled : theme.disabledText
            }
        }

        private func knobOrigin(_ width: CGFloat) -> CGFloat {
            if selected {
                return 20 + (pressed ? 7.5 : 9) - width / 2
            }
            return 20 - (pressed ? 7.5 : 9) - width / 2
        }

        /// CheckBox 的 20 点方框、13 点对勾与 250 毫秒裁切出现动画。
        private var checkbox: some View {
            let fill: Color
            let stroke: Color
            if !enabled {
                fill = .clear
                stroke = theme.strongStrokeDisabled
            } else if selected {
                fill = pressed ? theme.accentPressed : hovered ? theme.accentHover : theme.accent
                stroke = .clear
            } else {
                fill = pressed ? theme.controlAltPressed : hovered ? theme.controlAltHover : theme.controlAlt
                stroke = theme.strongStroke
            }
            return RoundedRectangle(cornerRadius: 6)
                .fill(fill)
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(stroke, lineWidth: 1) }
                .overlay {
                    if selected {
                        FluentIcon(symbol: "Checkmark48", size: 13)
                            .foregroundStyle(enabled ? theme.onAccent : theme.disabledText)
                            .mask(alignment: .leading) {
                                Rectangle().frame(width: 13 * reveal)
                            }
                    }
                }
                .frame(width: 20, height: 20)
        }

        /// RadioButton 的 20 点外圈、11 点内圆与悬停下缩放。
        private var radio: some View {
            let checkedFill = hovered ? theme.accentPressed : theme.accent
            let fill: Color
            let stroke: Color
            if !enabled {
                fill = selected ? theme.accent : .clear
                stroke = selected ? theme.accent : theme.strongStrokeDisabled
            } else if selected {
                fill = checkedFill
                stroke = checkedFill
            } else {
                fill = pressed ? theme.controlAltPressed : hovered ? theme.controlAltHover : theme.controlAlt
                stroke = theme.strongStroke
            }
            return Circle()
                .fill(fill)
                .overlay { Circle().strokeBorder(stroke, lineWidth: 1) }
                .overlay {
                    if selected || (enabled && pressed) {
                        Circle()
                            .fill(theme.onAccent)
                            .frame(width: 11, height: 11)
                            .scaleEffect(selected ? (pressed ? 0.95 : hovered ? 1.2 : 1) : 1)
                            .animation(reduceMotion ? nil : .linear(duration: 0.167), value: hovered)
                            .animation(reduceMotion ? nil : .linear(duration: 0.167), value: pressed)
                    }
                }
                .frame(width: 20, height: 20)
                .opacity(enabled || !selected ? 1 : 0.7)
        }
    }
}

/// ButtonStyle 本身不暴露按压状态，用 onChange 把它交给 ToggleSwitch 的滑块宽度。
private struct PressReportingButtonStyle: ButtonStyle {
    @Binding var pressed: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, value in
                pressed = value
            }
    }
}
