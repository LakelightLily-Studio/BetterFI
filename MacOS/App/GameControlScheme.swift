enum GameControlScheme: String, CaseIterable {
    case betterGI
    case faritone

    static let settingTitle = "控制游戏方案"

    var label: String {
        switch self {
        case .betterGI: "BetterGI 原版识图+模拟按键输入"
        case .faritone: "Faritone[实验性]"
        }
    }
}
