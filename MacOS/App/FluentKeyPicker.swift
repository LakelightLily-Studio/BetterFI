import SwiftUI

/// 纯自绘的拾取键下拉框，菜单在窗口级弹出层中显示，不会被卡片裁剪。
struct FluentKeyPicker: View {
    let keys: [String]
    let selection: String
    let choose: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var open = false
    @State private var source = FluentPopupSource()

    private var theme: FluentTheme { FluentTheme(dark: colorScheme == .dark) }

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 8) {
                Text(selection)
                Spacer(minLength: 8)
                FluentIcon(symbol: "ChevronDown24", size: 11)
                    .foregroundStyle(theme.secondary)
                    .rotationEffect(.degrees(open ? 180 : 0))
                    .animation(reduceMotion ? nil : .linear(duration: 0.167), value: open)
            }
            .frame(minWidth: 62)
        }
        .buttonStyle(FluentButtonStyle())
        .accessibilityLabel("选择拾取按键")
        .accessibilityValue(open ? "已展开" : "已折叠")
        .background {
            FluentPopupSourceProbe(source: source)
        }
        .onDisappear {
            if open { FluentPopupCenter.shared.close() }
        }
    }

    private var menu: some View {
        VStack(spacing: 0) {
            ForEach(keys, id: \.self) { key in
                Button {
                    choose(key)
                    FluentPopupCenter.shared.close()
                } label: {
                    HStack(spacing: 8) {
                        if selection == key {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(theme.accent)
                                .frame(width: 3, height: 16)
                        }
                        Text(key)
                        Spacer(minLength: 20)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(height: 33)
                    .contentShape(Rectangle())
                }
                .buttonStyle(FluentButtonStyle(appearance: .navigation))
                .padding(.horizontal, 6)
                .padding(.top, 4)
            }
        }
        .padding(.top, 4)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.flyout, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(theme.flyoutStroke, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.135), radius: 10, y: 5)
    }

    private func toggle() {
        if open {
            FluentPopupCenter.shared.close()
            return
        }
        guard let frame = source.frame else { return }
        let width = max(80, frame.width)
        open = true
        FluentPopupCenter.shared.present(
            anchor: CGPoint(x: frame.minX, y: frame.minY - 1),
            sourceRect: frame,
            width: width,
            estimatedWidth: width,
            estimatedHeight: CGFloat(keys.count) * 37 + 10,
            onClose: { open = false }
        ) {
            menu
        }
    }
}
