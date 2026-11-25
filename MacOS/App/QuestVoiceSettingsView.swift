import AVFoundation
import SwiftUI

/// 暂停配音期间编辑引擎、端点、默认声线和角色映射。
struct QuestVoiceSettingsView: View {
    let voice: QuestVoice
    @Environment(\.dismiss) private var dismiss
    @State private var draft: QuestVoiceConfiguration
    @State private var credentials: [QuestVoiceConfiguration.Engine: String] = [:]
    @State private var error = ""
    @State private var preview: Task<Void, Never>?
    @State private var installedVoices: [AVSpeechSynthesisVoice] = []

    init(voice: QuestVoice) {
        self.voice = voice
        _draft = State(initialValue: voice.configuration)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("自动配音设置").font(.headline).padding(18)
            Divider()
            Form {
                Picker("合成引擎", selection: $draft.engine) {
                    ForEach(QuestVoiceConfiguration.Engine.allCases) { engine in Text(engine.title).tag(engine) }
                }
                if draft.engine == .system {
                    Picker("默认声线", selection: $draft.systemVoice) {
                        Text("系统默认中文语音").tag("")
                        if !draft.systemVoice.isEmpty, !installedVoices.contains(where: { $0.identifier == draft.systemVoice }) {
                            Text(draft.systemVoice).tag(draft.systemVoice)
                        }
                        ForEach(installedVoices, id: \.identifier) { entry in
                            Text("\(entry.name) · \(entry.language)").tag(entry.identifier)
                        }
                    }
                } else {
                    TextField("服务根地址", text: provider(\.address))
                    if draft.engine != .gptSovits { TextField("默认声线 ID", text: provider(\.voice)) }
                    if draft.engine == .gptSovits {
                        TextField("后端参考音频路径", text: provider(\.reference))
                        TextField("参考音频原文", text: provider(\.prompt))
                        TextField("参考语言", text: provider(\.promptLanguage))
                    }
                    if draft.engine == .gptSovits || draft.engine == .vits {
                        TextField("对白语言", text: provider(\.language))
                    }
                    if draft.engine == .openAISpeech { TextField("模型", text: provider(\.model)) }
                    if draft.engine == .openAISpeech || draft.engine == .vits {
                        SecureField("服务密钥", text: Binding(get: { credentials[draft.engine] ?? "" },
                                                            set: { credentials[draft.engine] = $0 }))
                    }
                    Text("合成时会将识别到的台词发送给所选服务。")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("语速") {
                    Slider(value: $draft.rate, in: 0.5...2, step: 0.05)
                    Text(draft.rate.formatted(.number.precision(.fractionLength(2)))).monospacedDigit()
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("角色声线")
                    Text(draft.engine == .gptSovits
                         ? "每行填写「角色名=后端参考音频路径」。"
                         : "每行填写「角色名=声线 ID」。未配置的角色使用默认声线。")
                        .foregroundStyle(.secondary)
                    TextEditor(text: $draft.speakerVoices)
                        .font(.system(.body, design: .monospaced))
                        .frame(minHeight: 74)
                        .accessibilityLabel("角色声线映射")
                }
            }
            .formStyle(.grouped)
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                if !error.isEmpty || !voice.validation.isEmpty {
                    Text(error.isEmpty ? voice.validation : error)
                        .foregroundStyle(error.isEmpty ? Color.secondary : .red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button("校验配置") { error = ""; voice.validate(draft) }
                    Button(voice.validating ? "停止试听" : "试听") { togglePreview() }
                    Spacer()
                    Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("保存") { save() }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(16)
        }
        .frame(width: 550, height: 500)
        .onAppear {
            installedVoices = AVSpeechSynthesisVoice.speechVoices()
                .filter { $0.language.hasPrefix("zh") || $0.language.hasPrefix("ja") || $0.language.hasPrefix("en") }
                .sorted { ($0.language, $0.name) < ($1.language, $1.name) }
            loadCredential()
        }
        .onChange(of: draft.engine) { loadCredential() }
        .onDisappear { cancelPreview() }
    }

    private func provider(_ field: WritableKeyPath<QuestVoiceConfiguration.Provider, String>) -> Binding<String> {
        Binding(get: { draft[draft.engine][keyPath: field] }, set: { draft[draft.engine][keyPath: field] = $0 })
    }

    private func loadCredential() {
        guard draft.engine == .openAISpeech || draft.engine == .vits,
              credentials[draft.engine] == nil else { return }
        credentials[draft.engine] = QuestVoiceConfiguration.credential(for: draft.engine)
    }

    private func togglePreview() {
        error = ""
        if voice.validating { cancelPreview(); return }
        let snapshot = draft
        let key = credentials[draft.engine] ?? ""
        preview = Task { await voice.preview(snapshot, key: key) }
    }

    private func cancelPreview() {
        preview?.cancel()
        preview = nil
        voice.stopPreview()
    }

    private func save() {
        do {
            try draft.validate()
            for (engine, key) in credentials where key != QuestVoiceConfiguration.credential(for: engine) {
                try QuestVoiceConfiguration.saveCredential(key, for: engine)
            }
            try voice.save(draft)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
