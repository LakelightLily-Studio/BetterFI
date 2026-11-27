import SwiftUI

/// 编辑 OCR 无法读出数字时使用的角色冷却值，保存前保留原有配置。
struct SkillCooldownRuleEditor: View {
    let settings: SkillCooldownSettings
    let close: () -> Void
    @State private var rules: [SkillCooldownSettings.Rule]

    init(settings: SkillCooldownSettings, close: @escaping () -> Void) {
        self.settings = settings
        self.close = close
        _rules = State(initialValue: settings.rules.isEmpty ? [.init()] : settings.rules)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("游戏未显示冷却数字时，使用为该角色填写的秒数。留空时使用角色默认值。")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(spacing: 8) {
                    ForEach($rules) { $rule in
                        HStack(spacing: 8) {
                            TextField("角色名", text: $rule.name)
                                .modifier(FluentFieldStyle())
                            TextField("秒数（可留空）", text: $rule.seconds)
                                .modifier(FluentFieldStyle())
                                .frame(width: 135)
                            Button {
                                rules.removeAll { $0.id == rule.id }
                            } label: {
                                FluentIcon(symbol: "Delete24", size: 16)
                            }
                            .accessibilityLabel("删除这一条角色冷却规则")
                        }
                    }
                }
            }
            if hasInvalidSeconds {
                Text("冷却秒数须为非负数字。")
                    .foregroundStyle(.red)
            }
            HStack {
                Button("添加角色") { rules.append(.init()) }
                Spacer()
                Button("取消", action: close)
                Button("保存") {
                    settings.saveRules(rules.compactMap { rule in
                        let name = rule.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !name.isEmpty else { return nil }
                        var saved = rule
                        saved.name = name
                        saved.seconds = rule.seconds.trimmingCharacters(in: .whitespacesAndNewlines)
                        return saved
                    })
                    close()
                }
                .buttonStyle(FluentButtonStyle(appearance: .accent))
                .keyboardShortcut(.defaultAction)
                .disabled(hasInvalidSeconds)
            }
        }
        .padding(20)
        .frame(width: 500, height: 290)
    }

    private var hasInvalidSeconds: Bool {
        rules.contains { rule in
            let seconds = rule.seconds.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rule.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !seconds.isEmpty else { return false }
            return SkillCooldownSettings.parseSeconds(seconds) == nil
        }
    }
}
