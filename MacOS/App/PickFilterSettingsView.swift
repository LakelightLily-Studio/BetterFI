import SwiftUI

/// 在拾取窗口内设置过滤模式和该模式的自定义名单。
struct PickFilterSettingsView: View {
    static let sceneID = "pick-filter"
    @Bindable var model: GameProbeModel

    var body: some View {
        Form {
            Picker("过滤模式", selection: $model.pickFilterMode) {
                Text("黑名单").tag(PickNameFilter.Mode.blacklist)
                Text("白名单").tag(PickNameFilter.Mode.whitelist)
            }
            if model.pickFilterMode == .blacklist {
                LabeledContent("不拾取（精确）") {
                    TextField("不拾取（精确）", text: $model.blacklistExcludedNames, axis: .vertical)
                        .labelsHidden()
                        .modifier(FluentFieldStyle(multiline: true, minimumHeight: 44))
                }
                LabeledContent("模糊不拾取（包含）") {
                    TextField("模糊不拾取（包含）", text: $model.blacklistFuzzyNames, axis: .vertical)
                        .labelsHidden()
                        .modifier(FluentFieldStyle(multiline: true, minimumHeight: 44))
                }
                LabeledContent("忽略关键词（包含）") {
                    TextField("忽略关键词（包含）", text: $model.ignoredKeywords, axis: .vertical)
                        .labelsHidden()
                        .modifier(FluentFieldStyle(multiline: true, minimumHeight: 44))
                }
                Toggle("启用允许拾取名单", isOn: $model.blacklistAllowedEnabled)
                LabeledContent("允许拾取（精确）") {
                    TextField("允许拾取（精确）", text: $model.blacklistAllowedNames, axis: .vertical)
                        .labelsHidden()
                        .modifier(FluentFieldStyle(multiline: true, minimumHeight: 44))
                        .disabled(!model.blacklistAllowedEnabled)
                }
                Text("默认跳过内置黑名单。精确允许项可覆盖黑名单、关键词及图标排除。")
                    .foregroundStyle(.secondary)
            } else {
                LabeledContent("追加拾取（精确）") {
                    TextField("追加拾取（精确）", text: $model.whitelistAllowedNames, axis: .vertical)
                        .labelsHidden()
                        .modifier(FluentFieldStyle(multiline: true, minimumHeight: 44))
                }
                Toggle("启用不拾取名单", isOn: $model.whitelistExcludedEnabled)
                LabeledContent("不拾取（精确）") {
                    TextField("不拾取（精确）", text: $model.whitelistExcludedNames, axis: .vertical)
                        .labelsHidden()
                        .modifier(FluentFieldStyle(multiline: true, minimumHeight: 44))
                        .disabled(!model.whitelistExcludedEnabled)
                }
                Text("只拾取内置白名单、追加项和匹配到允许项的内置模糊规则。不拾取项优先。")
                    .foregroundStyle(.secondary)
            }
            Text("多个词用逗号、分号或换行分隔。")
                .foregroundStyle(.secondary)
        }
        .lineLimit(1...4)
        .padding(16)
        .frame(minWidth: 380, minHeight: 260)
    }
}
