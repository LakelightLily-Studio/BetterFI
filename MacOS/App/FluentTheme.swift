import CoreText
import SwiftUI

/// WPF-UI 4.3 的 Fluent 颜色和 BetterGI 所用字体。
struct FluentTheme {
    let dark: Bool

    var mica: Color { color(dark ? 0x202020 : 0xF3F3F3) }
    var text: Color { dark ? color(0xFFFFFF) : argb(0xE4000000) }
    var secondary: Color { dark ? argb(0xC5FFFFFF) : argb(0x9E000000) }
    var tertiary: Color { dark ? argb(0x87FFFFFF) : argb(0x72000000) }
    var disabledText: Color { dark ? argb(0x5DFFFFFF) : argb(0x5C000000) }
    var accent: Color { color(dark ? 0x60CDFF : 0x0067C0) }
    var accentHover: Color { accent.opacity(0.9) }
    var accentPressed: Color { accent.opacity(0.8) }
    var accentDisabled: Color { dark ? argb(0x28FFFFFF) : argb(0x37000000) }
    var caution: Color { color(dark ? 0xFCE100 : 0x9D5D00) }
    var cautionBackground: Color { color(dark ? 0x433519 : 0xFFF4CE) }
    var hover: Color { dark ? argb(0x0FFFFFFF) : argb(0x09000000) }
    var pressed: Color { dark ? argb(0x0AFFFFFF) : argb(0x06000000) }
    var selected: Color { hover }
    var card: Color { dark ? argb(0x0DFFFFFF) : argb(0xB3FFFFFF) }
    var cardHover: Color { controlHover }
    var cardPressed: Color { controlPressed }
    var stroke: Color { dark ? argb(0x19000000) : argb(0x0F000000) }
    var control: Color { dark ? argb(0x0FFFFFFF) : argb(0xB3FFFFFF) }
    var controlHover: Color { dark ? argb(0x15FFFFFF) : argb(0x80F9F9F9) }
    var controlPressed: Color { dark ? argb(0x08FFFFFF) : argb(0x4DF9F9F9) }
    var controlDisabled: Color { dark ? argb(0x0BFFFFFF) : argb(0x4DF9F9F9) }
    var inputActive: Color { dark ? argb(0xB31E1E1E) : .white }
    var controlStroke: Color { dark ? argb(0x12FFFFFF) : argb(0x0F000000) }
    var controlStrokeSecondary: Color { dark ? argb(0x18FFFFFF) : argb(0x29000000) }
    var strongStroke: Color { dark ? argb(0x8BFFFFFF) : argb(0x72000000) }
    var strongStrokeDisabled: Color { dark ? argb(0x28FFFFFF) : argb(0x37000000) }
    var controlAlt: Color { dark ? argb(0x19000000) : argb(0x06000000) }
    var controlAltHover: Color { dark ? argb(0x0BFFFFFF) : argb(0x0F000000) }
    var controlAltPressed: Color { dark ? argb(0x12FFFFFF) : argb(0x18000000) }
    var divider: Color { dark ? argb(0x15FFFFFF) : argb(0x0F000000) }
    var accentBorderTop: Color { argb(0x14FFFFFF) }
    var accentBorderBottom: Color { dark ? argb(0x23000000) : argb(0x66000000) }
    var elevationTop: Color { dark ? controlStrokeSecondary : controlStroke }
    var elevationBottom: Color { dark ? controlStroke : controlStrokeSecondary }
    var keyboardFocus: Color { dark ? argb(0x87FFFFFF) : argb(0xBE000000) }
    var captionHover: Color { dark ? argb(0x17FFFFFF) : argb(0x1A000000) }
    var solidControl: Color { color(dark ? 0x454545 : 0xFFFFFF) }
    var flyout: Color { color(dark ? 0x2C2C2C : 0xF9F9F9) }
    var flyoutStroke: Color { dark ? argb(0x33000000) : argb(0x0F000000) }
    var tabSelected: Color { color(dark ? 0x282828 : 0xF9F9F9) }
    var tabBorder: Color { dark ? argb(0x19000000) : argb(0x0F000000) }
    var onAccent: Color { dark ? .black : .white }
    var onAccentPressed: Color { (dark ? Color.black : .white).opacity(0.5) }
    var onAccentDisabled: Color { dark ? argb(0x77000000) : argb(0xA3FFFFFF) }
    var scrollThumb: Color { strongStroke }
    var scrollTrack: Color { color(dark ? 0x2C2C2C : 0xF9F9F9) }
    var sliderTrack: Color { strongStroke }
    var sliderOuterThumb: Color { solidControl }

    func color(_ rgb: UInt32) -> Color {
        Color(.sRGB, red: Double(rgb >> 16 & 255) / 255, green: Double(rgb >> 8 & 255) / 255,
              blue: Double(rgb & 255) / 255, opacity: 1)
    }

    /// WPF 颜色使用 #AARRGGBB 顺序，单独保留带透明度颜色的原始 Alpha。
    func argb(_ value: UInt32) -> Color {
        Color(.sRGB, red: Double(value >> 16 & 255) / 255, green: Double(value >> 8 & 255) / 255,
              blue: Double(value & 255) / 255, opacity: Double(value >> 24 & 255) / 255)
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
