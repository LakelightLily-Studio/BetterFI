import SwiftUI

/// 千音雅集卡片沿用原版乐曲、专辑和截图设置的结构。
struct MusicGameCard: View {
    let model: GameProbeModel

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                Label("自动千音雅集", systemImage: "music.note.list").font(.headline)
                LabeledContent {
                    if model.isMusicPlaying {
                        Button("停止", systemImage: "stop.fill", action: model.cancel)
                    } else {
                        Button("启动", systemImage: "play.fill", action: model.startMusicGame)
                            .buttonStyle(.borderedProminent)
                            .disabled(model.isBusy)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("【乐曲】演奏单个乐曲")
                        Text("在 16:10 游戏窗口进入演奏界面，选择垂落模式和「疏影引蝶映梅红」，使用默认 A S D J K L 键位。离开乐曲前请停止任务。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                Divider()
                LabeledContent("【专辑】全自动完成整个专辑", value: "未移植")
                LabeledContent("截图器检测音符", value: "ScreenCaptureKit")
                if let tutorial = URL(string: "https://www.bettergi.com/feats/task/music.html") {
                    Link("查看使用教程", destination: tutorial)
                }
            }
            .padding(8)
        }
    }
}
