import SwiftUI

/// 未移植的功能仅展示原版入口名称，不提供看似可用的按钮。
struct UnportedFeatureRow: View {
    let title: String
    let symbol: String

    var body: some View {
        GroupBox {
            HStack(spacing: 12) {
                Label(title, systemImage: symbol)
                Spacer()
                Text("未移植")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 5)
        }
    }
}
