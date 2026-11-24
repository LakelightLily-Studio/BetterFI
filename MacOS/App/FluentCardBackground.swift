import SwiftUI

/// 对应 swiftui-fluent 的卡片底色、左上角高光和可交互卡片的悬停色。
struct FluentCardBackground: View {
    let theme: FluentTheme
    var hovered = false

    var body: some View {
        LinearGradient(colors: [theme.color(theme.dark ? 0x1F1F1F : 0xFFFFFF),
                                theme.color(theme.dark ? 0x242424 : 0xFAFAFA)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay {
                LinearGradient(colors: [.white.opacity(theme.dark ? 0.035 : 0.22), .clear],
                               startPoint: .topLeading, endPoint: .center)
            }
            .overlay {
                if hovered {
                    LinearGradient(colors: [theme.color(theme.dark ? 0x0C3B5E : 0xCFE4FA)
                        .opacity(theme.dark ? 0.18 : 0.20), .clear],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// XAML 中用这两个默认画刷实现的自定义卡片也使用同一个底色。
    static func usesDefaultBrush(_ value: String?) -> Bool {
        guard let key = XamlElement.markup(value)?.value else { return false }
        return key == "CardBackground" || key == "CardBackgroundFillColorDefaultBrush"
    }
}
