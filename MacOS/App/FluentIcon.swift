import SwiftUI

/// 从 WPF-UI 的 Symbol 枚举取得对应 Fluent 字形。
struct FluentIcon: View {
    let symbol: String
    var size: CGFloat = 20
    var filled = false

    private static let symbols: [String: UInt32] = {
        guard let url = Bundle.main.url(forResource: "Symbols", withExtension: "json", subdirectory: "WindowsUI/Fonts"),
              let data = try? Data(contentsOf: url),
              let symbols = try? JSONDecoder().decode([String: UInt32].self, from: data) else { return [:] }
        return symbols
    }()

    var body: some View {
        Group {
            if let code = Self.symbols[filled ? "Filled/\(symbol)" : symbol],
               let scalar = UnicodeScalar(code) {
                Text(String(scalar))
                    .font(.custom(filled ? "FluentSystemIcons-Filled" : "FluentSystemIcons-Regular", fixedSize: size))
            } else if let code = Self.symbols[symbol], let scalar = UnicodeScalar(code) {
                Text(String(scalar)).font(.custom("FluentSystemIcons-Regular", fixedSize: size))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
