import SwiftUI

/// 保持原版独立任务页的卡片顺序，未提供功能的卡片只占位。
struct SoloTasksView: View {
    let model: GameProbeModel

    var body: some View {
        BetterGIPageLayout(title: "独立任务设置") {
            UnportedFeatureRow(title: "自动七圣召唤", symbol: "rectangle.on.rectangle")
            UnportedFeatureRow(title: "自动伐木", symbol: "tree")
            UnportedFeatureRow(title: "自动战斗", symbol: "shield")
            UnportedFeatureRow(title: "自动秘境", symbol: "door.left.hand.open")
            UnportedFeatureRow(title: "自动首领讨伐", symbol: "scope")
            UnportedFeatureRow(title: "自动幽境危战", symbol: "flag")
            UnportedFeatureRow(title: "全自动钓鱼（单个鱼塘）", symbol: "fish")
            UnportedFeatureRow(title: "自动地脉花", symbol: "leaf")
            MusicGameCard(model: model)
            UnportedFeatureRow(title: "自动烹饪", symbol: "fork.knife")
            UnportedFeatureRow(title: "自动连招（实验）", symbol: "bolt.horizontal")
            UnportedFeatureRow(title: "自动分解圣遗物", symbol: "sparkles")
            UnportedFeatureRow(title: "自动使用兑换码", symbol: "ticket")
            UnportedFeatureRow(title: "截取物品图标（开发者）", symbol: "camera.viewfinder")
        }
    }
}
