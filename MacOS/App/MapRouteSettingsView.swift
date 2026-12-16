import SwiftUI

/// 路线运行、账号冷却和动作使用的角色槽位。
struct MapRouteSettingsView: View {
    @Binding var options: MapRouteOptions
    var embedded = false
    let save: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !embedded { Text("路线运行设置").font(.title2.weight(.semibold)) }
            VStack(alignment: .leading, spacing: 10) {
                Toggle("执行中自动拾取", isOn: $options.autoPick)
                Stepper("每段失败后重试 \(options.retryCount) 次", value: $options.retryCount, in: 0...5)
                TextField("账号标记", text: $options.account, prompt: Text("用于区分各账号的路线冷却"))
                    .modifier(FluentFieldStyle())
                Stepper("路线冷却 \(options.cooldownHours) 小时", value: $options.cooldownHours, in: 0...168)
                TextField("队伍名称", text: $options.partyName)
                    .modifier(FluentFieldStyle())
                if !embedded { MapRoutePartyRulesView(options: $options) }
                slot("行走位", selection: $options.walkingSlot)
                Toggle("步行时自动短冲刺", isOn: $options.sprintWhileWalking)
                slot("生存位", selection: $options.guardianSlot)
                Stepper("生存位战技间隔 \(options.guardianIntervalSeconds) 秒", value: $options.guardianIntervalSeconds, in: 0...120)
                Toggle("长按生存位战技", isOn: $options.guardianHold)
                slot("纳西妲", selection: $options.nahidaSlot, automatic: true)
                slot("莉奈娅", selection: $options.linneaSlot, automatic: true)
                slot("水元素采集", selection: $options.hydroSlot, automatic: true)
                slot("雷元素采集", selection: $options.electroSlot, automatic: true)
                slot("风元素采集", selection: $options.anemoSlot, automatic: true)
                slot("火元素采集", selection: $options.pyroSlot, automatic: true)
                slot("挖矿", selection: $options.miningSlot, automatic: true)
                slot("聚集材料", selection: $options.lootSlot, automatic: true)
                TextField("自动战斗策略", text: $options.fightStrategy, axis: .vertical)
                    .lineLimit(2...5)
                    .modifier(FluentFieldStyle(multiline: true, minimumHeight: 70))
            }
            if !embedded { HStack {
                Spacer()
                Button("完成") {
                    save()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            } }
        }
        .padding(embedded ? 4 : 22)
        .frame(minWidth: 480, minHeight: 520, idealHeight: 660)
    }

    private func slot(_ title: String, selection: Binding<Int>, automatic: Bool = false) -> some View {
        Picker(title, selection: selection) {
            Text(automatic ? "自动识别" : "未指定").tag(0)
            ForEach(1...4, id: \.self) { Text("\($0) 号位").tag($0) }
        }
    }
}
