import SwiftUI

/// Fluent 单选下拉框，菜单在窗口级弹出层中显示，避免被卡片裁剪。
struct FluentComboBox: View {
    let title: String
    let options: [String]
    let selection: String
    var placeholder = ""
    var emptyText = "暂无选项"
    let style: FluentButtonStyle
    var popupCenter: FluentPopupCenter = .shared
    /// 小窗口的短列表可用独立浮层跨过窗口边界，仍复用 Fluent 菜单。
    var usesPopover = false
    let select: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var open = false
    @State private var source = FluentPopupSource()

    private var theme: FluentTheme { FluentTheme(dark: colorScheme == .dark) }

    var body: some View {
        if usesPopover {
            control.popover(isPresented: $open, arrowEdge: .bottom) {
                menu.frame(width: max(260, source.frame?.width ?? 0))
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            control
        }
    }

    private var control: some View {
        Button(action: toggle) {
            HStack(spacing: 0) {
                Text(selection.isEmpty ? placeholder : selection)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                FluentIcon(symbol: "ChevronDown24", size: 11)
                    .foregroundStyle(theme.secondary)
                    .padding(.leading, 8)
                    .rotationEffect(.degrees(open ? 180 : 0))
                    .animation(reduceMotion ? nil : .linear(duration: 0.167), value: open)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(style)
        .accessibilityLabel(title)
        .accessibilityValue(selection.isEmpty ? placeholder : selection)
        .accessibilityHint("展开选项")
        .background {
            FluentPopupSourceProbe(source: source)
        }
        .onDisappear {
            if open && !usesPopover { popupCenter.close() }
        }
    }

    private var menu: some View {
        VStack(spacing: 0) {
            if options.isEmpty {
                Text(emptyText)
                    .font(fluentFont())
                    .foregroundStyle(theme.tertiary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, minHeight: 33, alignment: .leading)
            } else {
                ForEach(options, id: \.self) { option in
                    Button {
                        select(option)
                        if usesPopover { open = false } else { popupCenter.close() }
                    } label: {
                        HStack(spacing: 8) {
                            if option == selection {
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(theme.accent)
                                    .frame(width: 3, height: 16)
                            }
                            Text(option)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 20)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .frame(minHeight: 33)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(FluentButtonStyle(appearance: .navigation))
                    .padding(.horizontal, 6)
                    .padding(.top, 4)
                }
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
        if usesPopover {
            open.toggle()
            return
        }
        if open {
            popupCenter.close()
            return
        }
        guard let frame = source.frame else { return }
        let width = max(260, frame.width)
        open = true
        popupCenter.present(
            anchor: CGPoint(x: frame.minX, y: frame.minY - 1),
            sourceRect: frame,
            width: width,
            estimatedWidth: width,
            estimatedHeight: max(42, CGFloat(options.count) * 37 + 10),
            onClose: { open = false }
        ) {
            menu
        }
    }
}
