import SwiftUI

/// CardControl 和 CardExpander 共用 WPF-UI 的 14×16 内边距与 24 点图标。
struct FluentCard<Icon: View, Header: View, BodyContent: View>: View {
    let expanded: Binding<Bool>?
    let hasIcon: Bool
    let contentPadding: EdgeInsets
    @ViewBuilder var icon: Icon
    @ViewBuilder var header: Header
    @ViewBuilder var contents: BodyContent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovered = false

    private var theme: FluentTheme { FluentTheme(dark: colorScheme == .dark) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if hasIcon {
                    icon.frame(width: 24, height: 24).padding(.trailing, 14)
                }
                header.frame(maxWidth: .infinity, alignment: .leading)
                if let expanded {
                    Button {
                        toggle(expanded)
                    } label: {
                        FluentIcon(symbol: "ChevronDown16", size: 16)
                            .rotationEffect(.degrees(expanded.wrappedValue ? 180 : 0))
                            .frame(width: 20, height: 24)
                    }
                    .buttonStyle(FluentButtonStyle(appearance: .navigation))
                    .accessibilityLabel(expanded.wrappedValue ? "折叠配置" : "展开配置")
                } else {
                    contents.padding(.leading, 14)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 16)
            .background(hovered && expanded != nil ? theme.hover : theme.card)
            .contentShape(Rectangle())
            .onTapGesture { if let expanded { toggle(expanded) } }
            .onHover { hovered = $0 }

            if expanded?.wrappedValue == true {
                contents
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(contentPadding)
                    .background(theme.card.opacity(0.65))
                    .transition(.opacity.combined(with: .offset(y: -4)))
            }
        }
        .clipShape(.rect(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(theme.stroke, lineWidth: 1).allowsHitTesting(false) }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.083), value: hovered)
    }

    private func toggle(_ expanded: Binding<Bool>) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.167)) {
            expanded.wrappedValue.toggle()
        }
    }
}
