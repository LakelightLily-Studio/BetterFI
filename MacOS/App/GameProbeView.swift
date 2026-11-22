import SwiftUI

/// 显示连接状态、截图和一次性操作入口。
struct GameProbeView: View {
    let model: GameProbeModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text("原神连接")
                    .font(.title2.weight(.semibold))
                Spacer()
                Label(model.hasGame ? "游戏已启动" : "等待 PlayCover 原神",
                      systemImage: model.hasGame ? "checkmark.circle" : "circle.dashed")
                    .foregroundStyle(.secondary)
            }

            Group {
                if let frame = model.frame {
                    Image(decorative: frame, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .accessibilityLabel("最近一张游戏截图")
                } else {
                    ContentUnavailableView("等待截图", systemImage: "macwindow",
                                           description: Text("启动 PlayCover 原神后，点按「截取画面」。"))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
            .clipShape(RoundedRectangle(cornerRadius: 10))

            HStack(spacing: 10) {
                Button("截取画面", systemImage: "camera", action: model.capturePreview)
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isBusy)
                Button("测试地图键 M", action: model.testMapKey)
                    .help("等待游戏切到前台并发送一次 M。预期地图打开，若已打开则关闭。")
                    .disabled(model.isBusy)
                Button("识别 F 提示", action: model.inspectPrompt)
                    .disabled(model.isBusy)
                Button("尝试拾取一次", action: model.pickOnce)
                    .help("只在游戏前台且画面匹配 F 提示时，发送一次 F。")
                    .disabled(model.isBusy)
                Spacer()
                Button("取消", action: model.cancel)
                    .keyboardShortcut(.cancelAction)
                    .disabled(!model.isBusy)
            }
            HStack(alignment: .firstTextBaseline) {
                Text(model.status)
                    .textSelection(.enabled)
                Spacer(minLength: 16)
                Button("检查权限", action: model.refreshPermissions)
                    .disabled(model.isBusy)
            }
            .font(.callout)
        }
        .padding(22)
        .frame(minWidth: 680, minHeight: 440)
        .task { model.refreshPermissions() }
    }
}
