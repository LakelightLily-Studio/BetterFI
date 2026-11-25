import SwiftUI

/// 实时触发页的配音开关、运行阶段和最近事件。
struct QuestVoiceCard: View {
    let model: GameProbeModel
    let theme: FluentTheme
    @State private var expanded = false
    @State private var showsSettings = false

    private var voice: QuestVoice { model.questVoice }

    var body: some View {
        FluentCard(expanded: $expanded, hasIcon: true,
                   contentPadding: EdgeInsets(top: 0, leading: 16, bottom: 16, trailing: 16),
                   fill: nil, outline: theme.controlStroke, lineWidth: 0, cornerRadius: 8,
                   disabledFill: theme.controlDisabled, disabledOutline: theme.controlStroke) {
            FluentIcon(symbol: "Speaker224", size: 23)
        } header: {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("自动配音（实验性）").fontWeight(.semibold)
                    Text("识别剧情对白的人物和台词并朗读。截图器启动后运行，独立任务期间暂停。")
                        .foregroundStyle(theme.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Toggle("自动配音", isOn: Binding(get: { voice.enabled }, set: { model.setQuestVoiceEnabled($0) }))
                    .labelsHidden()
                    .toggleStyle(FluentToggleStyle(shape: .track))
                    .padding(.trailing, 16)
            }
        } contents: {
            VStack(alignment: .leading, spacing: 13) {
                Divider()
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text("状态").fontWeight(.semibold).frame(width: 64, alignment: .leading)
                    Text(voice.status)
                }
                if !voice.validation.isEmpty {
                    Text(voice.validation).foregroundStyle(theme.secondary)
                        .padding(.leading, 78)
                }
                HStack(alignment: .top, spacing: 4) {
                    ForEach(QuestVoice.Stage.allCases, id: \.self) { step in
                        VStack(spacing: 6) {
                            Capsule().fill((voice.stage?.rawValue ?? -1) >= step.rawValue ? theme.accent : theme.controlStroke)
                                .frame(height: 3)
                            Text(step.title).foregroundStyle(theme.secondary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("配音流程")
                .accessibilityValue(voice.stage?.title ?? "待机")
                Divider()
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text("当前").fontWeight(.semibold).frame(width: 64, alignment: .leading)
                    VStack(alignment: .leading, spacing: 5) {
                        if voice.speaker.isEmpty {
                            Text("暂无台词").foregroundStyle(theme.tertiary)
                        } else {
                            Text("\(voice.speaker) · \(voice.voice)").fontWeight(.semibold)
                            Text(voice.dialogue).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                Divider()
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text("最近事件").fontWeight(.semibold).frame(width: 64, alignment: .leading)
                    VStack(alignment: .leading, spacing: 4) {
                        if voice.recent.isEmpty { Text("暂无运行事件") }
                        ForEach(Array(voice.recent.enumerated()), id: \.offset) { _, item in Text(item) }
                    }
                    .foregroundStyle(theme.secondary)
                }
                Divider()
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { actions }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 8) { actions }
                }
            }
        }
        .font(fluentFont(14))
        .padding(.bottom, 12)
        .sheet(isPresented: $showsSettings, onDismiss: { model.setQuestVoiceEditing(false) }) {
            QuestVoiceSettingsView(voice: voice)
        }
    }

    @ViewBuilder private var actions: some View {
        Button("设置…") {
            model.setQuestVoiceEditing(true)
            showsSettings = true
        }
        .buttonStyle(FluentButtonStyle(appearance: .accent))
        Button("校验配置") { voice.validate() }.buttonStyle(FluentButtonStyle())
        Button("打开日志") { voice.openLog(folder: false) }.buttonStyle(FluentButtonStyle())
        Button("打开日志目录") { voice.openLog(folder: true) }.buttonStyle(FluentButtonStyle())
    }
}
