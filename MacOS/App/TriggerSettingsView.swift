import SwiftUI

/// 按照原版实时触发页的顺序排列各项功能，目前接通自动拾取。
struct TriggerSettingsView: View {
    @Bindable var model: GameProbeModel
    @State private var showsPickRules = false

    var body: some View {
        BetterGIPageLayout(title: "实时触发的自动化任务设置") {
            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    LabeledContent {
                        if model.isAutoPicking {
                            Button("停止", systemImage: "stop.fill", action: model.cancel)
                        } else {
                            Button("启动", systemImage: "play.fill", action: model.startAutoPick)
                                .buttonStyle(.borderedProminent)
                                .disabled(model.isBusy)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Label("自动拾取", systemImage: "hand.tap").font(.headline)
                            Text("根据选择的名单模式，自动按下 F 拾取或交互。游戏失焦时暂停。")
                                .foregroundStyle(.secondary)
                        }
                    }
                    Divider()
                    Toggle("跳过对话／设置交互", isOn: $model.skipNonPickIcons)
                    HStack(spacing: 12) {
                        Toggle("按物品名称过滤", isOn: $model.nameFilterEnabled)
                        Button("名单设置…", action: showPickRules)
                            .disabled(!model.nameFilterEnabled)
                            .popover(isPresented: $showsPickRules) {
                                PickFilterSettingsView(model: model)
                            }
                    }
                    HStack(spacing: 10) {
                        Button("识别 F 提示", action: model.inspectPrompt)
                        Button("尝试拾取一次", action: model.pickOnce)
                    }
                    .disabled(model.isBusy)
                    if !model.lastPickDecision.isEmpty {
                        Text(model.lastItemName.isEmpty ? model.lastPickDecision :
                             "最近物品：\(model.lastItemName) · \(model.lastPickDecision)")
                            .foregroundStyle(.secondary)
                    }
                    if model.recognitionMilliseconds > 0 {
                        Text("已发送 \(model.interactionCount) 次 · 截图与识别 \(model.recognitionMilliseconds) ms · 名称 \(model.itemNameMilliseconds) ms")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(8)
            }
            UnportedFeatureRow(title: "自动剧情", symbol: "text.bubble")
            UnportedFeatureRow(title: "自动邀约", symbol: "person.2")
            UnportedFeatureRow(title: "半自动钓鱼", symbol: "fish")
            UnportedFeatureRow(title: "自动吃药", symbol: "cross.case")
            UnportedFeatureRow(title: "快速传送", symbol: "location")
            UnportedFeatureRow(title: "地图遮罩", symbol: "map")
            UnportedFeatureRow(title: "冷却提示", symbol: "hourglass")
            UnportedFeatureRow(title: "计时器样式调节", symbol: "timer")
        }
    }

    private func showPickRules() {
        showsPickRules = true
    }
}
