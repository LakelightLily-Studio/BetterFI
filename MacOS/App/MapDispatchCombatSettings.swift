import SwiftUI

/// 配置组的战斗设置以独立快照保存，使用与独立任务相同的字段和默认值。
struct MapDispatchCombatSettings: View {
    @Binding var values: AutoFightConfiguration.Advanced

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            LabeledContent("自动战斗超时（秒）") {
                TextField("自动战斗超时（秒）", value: $values.timeout, format: .number.grouping(.never))
                    .labelsHidden()
                    .modifier(FluentFieldStyle())
                    .frame(width: 112)
            }
            Section("战斗结束检测") {
                Toggle("更快触发战斗结束检查", isOn: $values[AutoFightConfiguration.Toggle.fastCheck])
                field("快速检查条件（秒数或角色名，以分号分隔）", .fastCheck)
                Toggle("切换角色后检查（条件 JSON）", isOn: $values[.checkAfterSwitch])
                field("动作后摇延时（如 0.4;钟离,1.4）", .checkDelay)
                field("队伍界面检测延时（秒）", .probeDelay)
                number(.initialBlock)
                Toggle("使用派蒙辅助检测", isOn: $values[.paimonCheck])
                number(.paimonDelay)
                Toggle("旋转寻找敌人", isOn: $values[.rotateSearch])
                number(.speed)
                Toggle("开战前先寻敌", isOn: $values[.initialSearch])
                Toggle("元素爆发前检查", isOn: $values[.checkBeforeBurst])
                Toggle("敌人可见时跳过检查", isOn: $values[.skipWhileVisible])
            }
            Section("索敌与出招") {
                Toggle("战斗中持续索敌", isOn: $values.targetEnemies)
                number(.lostDelay)
                number(.targetingInterval)
                Picker("伤害数字识别", selection: $values[.damageMode]) {
                    Text("颜色识别").tag("Color")
                    Text("OCR 识别").tag("Ocr")
                    Text("关闭").tag("Disabled")
                }
                Toggle("绘制识别结果", isOn: $values[.drawRecognition])
                field("按技能冷却调度（如 白术;钟离,12）", .cooldownRules)
                Picker("盾奶位角色", selection: $values[.guardian]) {
                    Text("关闭").tag("")
                    ForEach(1...4, id: \.self) { Text("第 \($0) 槽").tag(String($0)) }
                }
                Toggle("长按盾奶位战技", isOn: $values[.guardianHold])
                Toggle("盾奶位无须出招时跳过", isOn: $values[.guardianSkip])
                Toggle("允许盾奶位使用元素爆发", isOn: $values[.guardianBurst])
                Toggle("检测游泳并恢复", isOn: $values[.detectSwimming])
            }
            Section("战后拾取") {
                number(.pickupLength)
                number(.pickupThreshold)
                Toggle("战后聚拢掉落物", isOn: $values[.gather])
                Toggle("琴二次聚拢", isOn: $values[.doubleGather])
                Toggle("检测精英经验后拾取", isOn: $values[.eliteExperience])
                field("战后拾取队伍名称", .pickupParty)
                Picker("仅拾取精英掉落", selection: $values[.eliteDrops]) {
                    Text("关闭").tag("Closed")
                    Text("普通敌人允许自动拾取").tag("AllowAutoPickupForNonElite")
                    Text("普通敌人关闭自动拾取").tag("DisableAutoPickupForNonElite")
                }
            }
        }
    }

    private func field(_ title: String, _ key: AutoFightConfiguration.Text) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .accessibilityHidden(true)
            TextField(title, text: $values[key])
                .labelsHidden()
                .modifier(FluentFieldStyle())
        }
    }

    private func number(_ key: AutoFightConfiguration.Number) -> some View {
        LabeledContent(key.details.title) {
            TextField(key.details.title, value: $values[key], format: .number.grouping(.never))
                .labelsHidden()
                .modifier(FluentFieldStyle())
                .frame(width: 112)
        }
    }
}
