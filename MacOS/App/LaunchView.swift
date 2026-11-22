import SwiftUI

/// 启动页中的截图和权限诊断，以及暂未移植的启动选项。
struct LaunchView: View {
    let model: GameProbeModel

    var body: some View {
        BetterGIPageLayout(title: "启动") {
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Text("BetterGI").font(.largeTitle.weight(.semibold))
                    Text("更好的原神，免费且开源").foregroundStyle(.secondary)
                    if let docs = URL(string: "https://www.bettergi.com/") {
                        Link("查看文档与教程", destination: docs)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    LabeledContent("BetterGI 截图器", value: "ScreenCaptureKit")
                    Text("在 PlayCover 启动原神并启用键鼠界面。各任务会按需启动截图。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Button("截取画面", systemImage: "camera", action: model.capturePreview)
                            .buttonStyle(.borderedProminent)
                        Button("检查权限", action: model.refreshPermissions)
                        Button("测试地图键 M", action: model.testMapKey)
                    }
                    .disabled(model.isBusy)
                }
                .padding(8)
            }
            if let frame = model.frame {
                Image(decorative: frame, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 360)
                    .clipShape(.rect(cornerRadius: 8))
                    .accessibilityLabel("最近一张游戏截图")
            }
            UnportedFeatureRow(title: "手动选择窗口", symbol: "macwindow")
            UnportedFeatureRow(title: "同时启动原神", symbol: "play.rectangle")
            UnportedFeatureRow(title: "云原神网页版", symbol: "cloud")
            UnportedFeatureRow(title: "BetterGI 桌面分身", symbol: "rectangle.on.rectangle")
        }
    }
}
