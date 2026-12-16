import SwiftUI

struct AutoComboTreePreview: View {
    let plan: AutoComboPlan?
    @State private var expanded = false

    var body: some View {
        if let plan {
            Button("查看行为树") { expanded.toggle() }
                .buttonStyle(FluentButtonStyle())
                .popover(isPresented: $expanded) {
                    ScrollView {
                        Text(plan.text)
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                    }
                    .frame(minWidth: 320, idealWidth: 400, maxWidth: 500, minHeight: 180, maxHeight: 360)
                }
        }
    }
}

/// 复用独立任务卡片，为可编辑的模型列表和角色战术提供原生输入。
struct AutoComboModelField: View {
    @Bindable var settings: AutoComboSettings

    var body: some View {
        HStack(spacing: 6) {
            let field: AutoComboSettings.Field = .model
            TextField("模型名称", text: $settings[field])
                .modifier(FluentFieldStyle())
            if !settings.models.isEmpty {
                Menu {
                    ForEach(settings.models, id: \.self) { name in
                        Button(name) { settings[field] = name }
                    }
                } label: {
                    Image(systemName: "chevron.down")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("选择从服务读取的模型")
            }
        }
    }
}

/// 自定义角色描述按原版角色名存储，每行分别保存。
struct AutoComboDescriptionEditor: View {
    @Bindable var settings: AutoComboSettings
    @State private var name = ""
    @State private var description = ""
    @State private var issue: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(settings.descriptions.keys.sorted(), id: \.self) { avatar in
                HStack {
                    Text(avatar)
                    TextField("角色战术描述", text: Binding(
                        get: { settings.descriptions[avatar, default: ""] },
                        set: { settings.descriptions[avatar] = $0 }))
                        .modifier(FluentFieldStyle())
                    Button("删除") { settings.descriptions.removeValue(forKey: avatar) }
                        .accessibilityLabel("删除\(avatar)的描述")
                }
            }
            HStack {
                TextField("角色名", text: $name)
                    .modifier(FluentFieldStyle())
                    .frame(idealWidth: 110, maxWidth: 150)
                TextField("角色战术描述", text: $description)
                    .modifier(FluentFieldStyle())
                Button("添加") {
                    guard let avatar = CombatStrategyLibrary.avatar(named: name.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                        issue = "请填写已知的原版角色名。"
                        return
                    }
                    settings.descriptions[avatar.name] = description
                    name = ""
                    description = ""
                    issue = nil
                }
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                          description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let issue { Text(issue).foregroundStyle(.red) }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
    }
}
