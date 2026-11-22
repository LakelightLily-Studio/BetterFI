import SwiftUI

/// 显示自动拾取状态、截图预览和手动诊断入口。
struct GameProbeView: View {
    @Bindable var model: GameProbeModel
    @State private var showsPickRules = false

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

            HStack(spacing: 12) {
                Button("启动自动拾取", systemImage: "play.fill", action: model.startAutoPick)
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isBusy)
                Button("停止", systemImage: "stop.fill", action: model.cancel)
                    .keyboardShortcut(.cancelAction)
                    .disabled(!model.isBusy)
                Spacer()
                Text("已发送 \(model.interactionCount) 次交互")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            HStack(spacing: 12) {
                Toggle("跳过对话/设置交互", isOn: $model.skipNonPickIcons)
                Toggle("按物品名称过滤", isOn: $model.nameFilterEnabled)
                Button("名单设置…", action: showPickRules)
                    .disabled(!model.nameFilterEnabled)
                    .popover(isPresented: $showsPickRules) {
                        PickFilterSettingsView(model: model)
                    }
                Spacer()
                Text(model.lastItemName.isEmpty ? model.lastPickDecision : "最近物品：\(model.lastItemName)")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text("切回游戏后自动识别 F 提示；失焦时暂停。可从菜单栏停止。F 也会触发对话等交互。")
                .font(.callout)
                .foregroundStyle(.secondary)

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
                    .disabled(model.isBusy)
                Button("测试地图键 M", action: model.testMapKey)
                    .help("等待游戏切到前台并发送一次 M。预期地图打开，若已打开则关闭。")
                    .disabled(model.isBusy)
                Button("识别 F 提示", action: model.inspectPrompt)
                    .disabled(model.isBusy)
                Button("尝试拾取一次", action: model.pickOnce)
                    .help("只在游戏前台且画面匹配 F 提示时，发送一次 F。")
                    .disabled(model.isBusy)
            }
            HStack(alignment: .firstTextBaseline) {
                Text(model.status)
                    .textSelection(.enabled)
                Spacer(minLength: 16)
                if model.recognitionMilliseconds > 0 {
                    Text("截图与识别 \(model.recognitionMilliseconds) ms")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                if model.itemNameMilliseconds > 0 {
                    Text("名称 \(model.itemNameMilliseconds) ms")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Button("检查权限", action: model.refreshPermissions)
                    .disabled(model.isBusy)
            }
            .font(.callout)
        }
        .padding(22)
        .frame(minWidth: 680, minHeight: 440)
        .task { model.refreshPermissions() }
    }

    private func showPickRules() {
        showsPickRules = true
    }
}
