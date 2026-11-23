import SwiftUI

/// Fluent 下拉框和菜单共用的弹出列表，菜单项沿用其原版标签和命令。
struct FluentFlyout<Label: View, Contents: View>: View {
    let action: String
    @ViewBuilder var label: Label
    @ViewBuilder var contents: Contents
    @Environment(\.colorScheme) private var colorScheme
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 8) {
                label
                FluentIcon(symbol: "ChevronDown12", size: 12)
            }
        }
        .buttonStyle(FluentButtonStyle())
        .accessibilityLabel(action)
        .accessibilityValue(open ? "已展开" : "已折叠")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 1) {
                contents
            }
            .padding(4)
            .background(FluentTheme(dark: colorScheme == .dark).flyout)
            .onDisappear { open = false }
            .environment(\.dismissFluentFlyout, { open = false })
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
