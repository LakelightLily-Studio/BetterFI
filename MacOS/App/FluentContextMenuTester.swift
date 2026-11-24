import SwiftUI

/// 菜单栏诊断入口使用的右键菜单测试面板，不参与正式业务界面。
struct FluentContextMenuTester: View {
    let theme: FluentTheme
    let close: () -> Void

    @State private var lastAction = "尚未执行"

    var body: some View {
        ZStack {
            Color.black.opacity(theme.dark ? 0.24 : 0.12)
                .ignoresSafeArea()
                .accessibilityHidden(true)

            VStack(spacing: 0) {
                HStack {
                    Text("Fluent 右键菜单测试")
                        .font(fluentFont(12))
                        .foregroundStyle(theme.text)
                    Spacer()
                    Button(action: close) {
                        FluentIcon(symbol: "Dismiss16", size: 12)
                            .frame(width: 44, height: 30)
                    }
                    .buttonStyle(FluentButtonStyle(appearance: .close))
                    .accessibilityLabel("关闭测试面板")
                }
                .padding(.leading, 16)
                .frame(height: 32)
                .background(theme.hover.opacity(0.24))

                VStack(alignment: .leading, spacing: 12) {
                    Text("在下面的矩形区域点右键，或用触控板双指点按。菜单应完整弹出，不被卡片或面板裁剪。")
                        .font(fluentFont())
                        .foregroundStyle(theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    ZStack {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(theme.card)
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(theme.controlStroke, lineWidth: 1)
                        VStack(spacing: 8) {
                            FluentIcon(symbol: "CursorClick24", size: 24)
                                .foregroundStyle(theme.accent)
                            Text("在此区域点右键")
                                .font(fluentFont(14, .semibold))
                                .foregroundStyle(theme.text)
                        }
                    }
                    .frame(height: 120)
                    .background {
                        FluentContextMenuRegion { entries }
                    }

                    Text("最近执行：\(lastAction)")
                        .font(fluentFont(12))
                        .foregroundStyle(theme.tertiary)

                    Button("直接弹出测试菜单（绕过右键）") {
                        FluentContextMenuCenter.shared.presentGlobalSample()
                    }
                    .buttonStyle(FluentButtonStyle())
                }
                .padding(20)
            }
            .frame(width: 480)
            .background(theme.flyout, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(theme.flyoutStroke, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(theme.dark ? 0.36 : 0.20), radius: 22, y: 8)
        }
        .accessibilityElement(children: .contain)
    }

    private var entries: [FluentContextMenuEntry] {
        [
            FluentContextMenuEntry(title: "普通菜单项", icon: "Add24") {
                lastAction = "普通菜单项"
            },
            FluentContextMenuEntry(title: "可勾选菜单项", icon: "Settings24",
                                   isCheckable: true, isChecked: true) {
                lastAction = "可勾选菜单项"
            },
            .separator(),
            FluentContextMenuEntry(title: "禁用菜单项", icon: "Delete24", isEnabled: false),
            FluentContextMenuEntry(title: "带快捷键的菜单项", icon: "Document24", shortcut: "⌘T") {
                lastAction = "带快捷键的菜单项"
            }
        ]
    }
}
