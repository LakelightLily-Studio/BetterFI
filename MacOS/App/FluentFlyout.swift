import SwiftUI

/// Fluent 下拉框和菜单共用的弹出列表，菜单在窗口级弹出层中显示。
struct FluentFlyout<Label: View, Contents: View>: View {
    let action: String
    @ViewBuilder var label: Label
    @ViewBuilder var contents: Contents
    @Environment(\.colorScheme) private var colorScheme
    @State private var open = false
    @State private var source = FluentPopupSource()

    private var theme: FluentTheme { FluentTheme(dark: colorScheme == .dark) }

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 8) {
                label
                FluentIcon(symbol: "ChevronDown12", size: 10)
            }
        }
        .buttonStyle(FluentButtonStyle())
        .accessibilityLabel(action)
        .accessibilityValue(open ? "已展开" : "已折叠")
        .background {
            FluentPopupSourceProbe(source: source)
        }
        .onDisappear {
            if open { FluentPopupCenter.shared.close() }
        }
    }

    private var menu: some View {
        VStack(alignment: .leading, spacing: 0) {
            contents
        }
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.flyout, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(theme.flyoutStroke, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.135), radius: 10, y: 5)
        .environment(\.dismissFluentFlyout, { FluentPopupCenter.shared.close() })
    }

    private func toggle() {
        if open {
            FluentPopupCenter.shared.close()
            return
        }
        guard let frame = source.frame else { return }
        open = true
        FluentPopupCenter.shared.present(
            anchor: CGPoint(x: frame.minX, y: frame.minY - 1),
            sourceRect: frame,
            width: 196,
            estimatedWidth: 196,
            estimatedHeight: 280,
            onClose: { open = false }
        ) {
            menu
        }
    }
}

private struct DismissFluentFlyoutKey: EnvironmentKey {
    static let defaultValue: @MainActor @Sendable () -> Void = {}
}

extension EnvironmentValues {
    var dismissFluentFlyout: @MainActor @Sendable () -> Void {
        get { self[DismissFluentFlyoutKey.self] }
        set { self[DismissFluentFlyoutKey.self] = newValue }
    }
}
