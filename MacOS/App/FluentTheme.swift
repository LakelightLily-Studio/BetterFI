import CoreText
import SwiftUI

/// WPF-UI 4.3 的 Fluent 颜色和 BetterGI 所用字体。
struct FluentTheme {
    let dark: Bool

    var mica: Color { color(dark ? 0x202020 : 0xF3F3F3) }
    var text: Color { dark ? .white : .black.opacity(0.8956) }
    var secondary: Color { text.opacity(dark ? 0.773 : 0.69) }
    var tertiary: Color { text.opacity(dark ? 0.529 : 0.50) }
    var accent: Color { color(dark ? 0x60CDFF : 0x0067C0) }
    var caution: Color { color(dark ? 0xFCE100 : 0x9D5D00) }
    var cautionBackground: Color { color(dark ? 0x433519 : 0xFFF4CE) }
    var hover: Color { text.opacity(dark ? 0.0605 : 0.0373) }
    var pressed: Color { text.opacity(dark ? 0.0419 : 0.0241) }
    var selected: Color { hover }
    var card: Color { dark ? .white.opacity(0.0512) : .white.opacity(0.70) }
    var control: Color { dark ? .white.opacity(0.0605) : .white.opacity(0.70) }
    var stroke: Color { .black.opacity(dark ? 0.098 : 0.085) }
    var strongStroke: Color { text.opacity(dark ? 0.155 : 0.145) }
    var flyout: Color { color(dark ? 0x2C2C2C : 0xFCFCFC) }
    var onAccent: Color { dark ? .black : .white }

    func color(_ rgb: UInt32) -> Color {
        Color(.sRGB, red: Double(rgb >> 16 & 255) / 255, green: Double(rgb >> 8 & 255) / 255,
              blue: Double(rgb & 255) / 255, opacity: 1)
    }

    /// 注册随原版程序分发的原始字库。
    static func registerFonts() {
        for name in ["MiSans-Regular", "Fgi-Regular", "FluentSystemIcons-Regular", "FluentSystemIcons-Filled"] {
            guard let url = Bundle.main.url(forResource: name, withExtension: "ttf", subdirectory: "WindowsUI/Fonts") else { continue }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
}

/// 使控件沿用原版 MiSans，而在未打包的开发环境下可回退到系统字体。
func fluentFont(_ size: CGFloat = 14, _ weight: Font.Weight = .regular) -> Font {
    .custom("MiSans-Regular", fixedSize: size).weight(weight)
}
