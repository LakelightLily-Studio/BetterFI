import SwiftUI

/// CardControl 和 CardExpander 共用 WPF-UI 的 14×16 内边距、24 点图标与 1 像素描边。
struct FluentCard<Icon: View, Header: View, BodyContent: View>: View {
    let expanded: Binding<Bool>?
    let hasIcon: Bool
    let contentPadding: EdgeInsets
    let fill: Color
    let outline: Color
    let lineWidth: CGFloat
    let cornerRadius: CGFloat
    let disabledFill: Color
    let disabledOutline: Color
    @ViewBuilder var icon: Icon
    @ViewBuilder var header: Header
    @ViewBuilder var contents: BodyContent

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .circular)
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if hasIcon {
                    icon.frame(width: 24, height: 24).padding(.trailing, 14)
                }
                header.frame(maxWidth: .infinity, alignment: .leading)
                if let expanded {
                    FluentIcon(symbol: "ChevronDown24", size: 16)
                        .rotationEffect(.degrees(expanded.wrappedValue ? 180 : 0))
                        .animation(reduceMotion ? nil : .linear(duration: 0.167), value: expanded.wrappedValue)
                        .frame(width: 16, height: 24)
                        .accessibilityHidden(true)
                } else {
                    contents.padding(.leading, 14)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 16)
            .contentShape(Rectangle())
            .onTapGesture { if let expanded { toggle(expanded) } }
            .accessibilityAddTraits(expanded == nil ? [] : .isButton)

            if let expanded {
                contents
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(contentPadding)
                    .background(isEnabled ? fill : disabledFill)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                    .frame(height: expanded.wrappedValue ? contentHeight : 0, alignment: .top)
                    .clipped()
                    .allowsHitTesting(expanded.wrappedValue)
                    .accessibilityHidden(!expanded.wrappedValue)
            }
        }
        .background(isEnabled ? fill : disabledFill)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(isEnabled ? outline : disabledOutline, lineWidth: lineWidth)
                .allowsHitTesting(false)
        }
        .clipped()
    }

    private func toggle(_ expanded: Binding<Bool>) {
        let duration = expanded.wrappedValue ? 0.167 : 0.333
        let curve: Animation = expanded.wrappedValue
            ? .timingCurve(1, 1, 0, 1, duration: duration)
            : .timingCurve(0, 0, 0, 1, duration: duration)
        withAnimation(reduceMotion ? nil : curve) {
            expanded.wrappedValue.toggle()
        }
    }
}

/// Card 控件没有标题行，内容整体按 14×16 内边距铺在单层描边内。
struct FluentSimpleCard<Content: View>: View {
    let padding: EdgeInsets
    let fill: Color
    let outline: Color
    let lineWidth: CGFloat
    let cornerRadius: CGFloat
    let disabledFill: Color
    let disabledOutline: Color
    @ViewBuilder var content: Content

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .circular)
        content
            .padding(padding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(isEnabled ? fill : disabledFill)
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(isEnabled ? outline : disabledOutline, lineWidth: lineWidth)
                    .allowsHitTesting(false)
            }
    }
}

/// CardAction 的图标、内容和右侧箭头保持 WPF-UI 的三列布局。
struct FluentCardAction<Icon: View, Content: View>: View {
    let insets: EdgeInsets
    let hasIcon: Bool
    let showsChevron: Bool
    let action: (() -> Void)?
    @ViewBuilder var icon: Icon
    @ViewBuilder var content: Content

    var body: some View {
        Button { action?() } label: {
            HStack(spacing: 0) {
                if hasIcon {
                    icon.frame(width: 24, height: 24).padding(.trailing, 14)
                }
                content.frame(maxWidth: .infinity, alignment: .leading)
                if showsChevron {
                    FluentIcon(symbol: "ChevronRight24", size: 16).padding(.leading, 4)
                }
            }
        }
        .buttonStyle(FluentButtonStyle(appearance: .card, insets: insets))
        .disabled(action == nil)
    }
}
