import SwiftUI

/// 按路线内容选择队伍，并为当前队伍指定行走和生存角色。
struct MapRoutePartyRulesView: View {
    @Binding var options: MapRouteOptions

    var body: some View {
        Toggle("启用条件配队和角色规则", isOn: $options.conditionsEnabled)
        if options.conditionsEnabled {
            DisclosureGroup("配队规则") {
                Text("队伍名称留空时，依次匹配路线动作、采集物目录和「全部」。")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach($options.partyRules) { $rule in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Picker("条件", selection: $rule.subject) {
                                ForEach(MapRouteOptions.PartyRule.Subject.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                            }
                            Spacer()
                            remove("配队规则") { options.partyRules.removeAll { $0.id == rule.id } }
                        }
                        TextField(rule.subject == .action ? "动作名称或代码" : "目录名或全部", text: $rule.matches)
                            .modifier(FluentFieldStyle())
                        TextField("要切换的队伍名称", text: $rule.team)
                            .modifier(FluentFieldStyle())
                    }
                    .padding(.vertical, 4)
                }
                Button("添加配队规则", systemImage: "plus") { options.partyRules.append(.init()) }
            }
            DisclosureGroup("角色规则") {
                Text("手动槽位优先。可用顿号分隔多个角色名。")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach($options.avatarRules) { $rule in
                    HStack {
                        Picker("用途", selection: $rule.role) {
                            ForEach(MapRouteOptions.AvatarRule.Role.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        TextField("角色名", text: $rule.names).modifier(FluentFieldStyle())
                        remove("角色规则") { options.avatarRules.removeAll { $0.id == rule.id } }
                    }
                }
                Button("添加角色规则", systemImage: "plus") { options.avatarRules.append(.init()) }
            }
        }
    }

    private func remove(_ name: String, action: @escaping () -> Void) -> some View {
        Button(role: .destructive, action: action) { Image(systemName: "minus.circle") }
            .accessibilityLabel("移除\(name)")
    }
}
