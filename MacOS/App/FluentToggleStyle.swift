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

        private var theme: FluentTheme { FluentTheme(dark: colorScheme == .dark) }

        var body: some View {
            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.167)) { configuration.isOn.toggle() }
            } label: {
                HStack(spacing: 8) {
                    indicator
                    configuration.label
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovered = $0 }
            .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
            .accessibilityValue(configuration.isOn ? "开启" : "关闭")
        }

        @ViewBuilder private var indicator: some View {
            let selected = configuration.isOn
            let fill = selected ? theme.accent : theme.control
            let stroke = selected ? Color.clear : theme.secondary.opacity(0.67)
            switch shape {
            case .track:
                Capsule()
                    .fill(fill)
                    .overlay { Capsule().strokeBorder(stroke, lineWidth: 1) }
                    .overlay(alignment: .leading) {
                        Circle()
                            .fill(selected ? theme.onAccent : theme.secondary)
                            .frame(width: hovered ? 14 : 12, height: hovered ? 14 : 12)
                            .offset(x: selected ? 24 : 4)
                    }
                    .frame(width: 40, height: 20)
                    .opacity(enabled ? 1 : 0.40)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.083), value: hovered)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.167), value: selected)
            case .check:
                RoundedRectangle(cornerRadius: 4)
                    .fill(fill)
                    .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(stroke, lineWidth: 1) }
                    .overlay {
                        if selected { FluentIcon(symbol: "Checkmark16", size: 16).foregroundStyle(theme.onAccent) }
                    }
                    .frame(width: 20, height: 20)
                    .opacity(enabled ? 1 : 0.40)
            case .radio:
                Circle()
                    .fill(theme.control)
                    .overlay {
                        Circle().strokeBorder(selected ? theme.accent : stroke, lineWidth: selected ? 2 : 1)
                    }
                    .overlay {
                        if selected { Circle().fill(theme.accent).frame(width: 10, height: 10) }
                    }
                    .frame(width: 20, height: 20)
                    .opacity(enabled ? 1 : 0.40)
            }
        }
    }
}
