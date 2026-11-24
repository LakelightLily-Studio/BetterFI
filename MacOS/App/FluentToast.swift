import SwiftUI

/// 使用 Fluent 警告色和字形，在主窗口内容上显示短时提示。
struct FluentToast: View {
    let message: String
    let theme: FluentTheme
    let dismiss: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        HStack(spacing: 12) {
            FluentIcon(symbol: "Warning20", filled: true)
                .foregroundStyle(theme.caution)
            Text(message)
                .font(fluentFont())
                .foregroundStyle(theme.text)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: dismiss) {
                FluentIcon(symbol: "Dismiss16", size: 16)
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(FluentButtonStyle(appearance: .navigation))
            .accessibilityLabel("关闭提示")
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .background(theme.cautionBackground, in: shape)
        .overlay { shape.strokeBorder(theme.flyoutStroke, lineWidth: 1).allowsHitTesting(false) }
        .shadow(color: .black.opacity(theme.dark ? 0.32 : 0.17), radius: 9, y: 3)
    }
}
