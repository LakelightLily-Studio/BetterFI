import SwiftUI

/// 延续原版页面标题与纵向卡片列表，卡片随窗口宽度伸展。
struct BetterFIPageLayout<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        FluentScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(title)
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.bottom, 4)
                content
            }
            .frame(maxWidth: 900)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .frame(maxHeight: .infinity)
    }
}
