import SwiftUI

/// 快捷键页中已接入的实时触发设置项。
struct AutoStoryShortcutPage: View {
    let shortcuts: AutoStoryShortcuts
    let theme: FluentTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("快捷键设置").font(fluentFont()).fontWeight(.semibold)
            Text("原神位于前台时生效。实时触发快捷键需要先启动截图器或相应触发器。")
                .foregroundStyle(theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                ForEach(AutoStoryShortcuts.Item.allCases) { item in
                    if item != .story { Divider() }
                    HStack(spacing: 12) {
                        Text(item.title)
                        Spacer()
                        Button(shortcuts.editing == item ? "等待输入…" : shortcuts.label(for: item)) {
                            shortcuts.edit(item)
                        }
                        .buttonStyle(FluentButtonStyle(minWidth: 104))
                        .accessibilityLabel(item.title)
                        .accessibilityValue(shortcuts.label(for: item))
                        Button("清除") { shortcuts.clear(item) }
                            .buttonStyle(FluentButtonStyle())
                            .disabled(shortcuts.label(for: item) == "未设置")
                            .accessibilityLabel("清除\(item.title)")
                    }
                    .padding(12)
                }
            }
            .background {
                FluentCardBackground(theme: theme)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 6).strokeBorder(theme.stroke).allowsHitTesting(false)
            }
            if !shortcuts.message.isEmpty {
                Text(shortcuts.message).foregroundStyle(theme.secondary)
            }
        }
        .font(fluentFont())
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .onDisappear(perform: shortcuts.endEditing)
    }
}
