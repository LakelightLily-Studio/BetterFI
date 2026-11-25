/// 对照 Windows ViewModel 的初始状态，为尚未移植的页面提供占位展示值。
enum WindowsPageDefaults {
    static func values(for page: String) -> [String: String] {
        switch page {
        case "OneDragonFlowPage":
            return [
                "TaskList.Count": "0",
                "SelectedConfig": "默认配置",
                "SelectedConfig.CraftingBenchCountry": "枫丹",
                "SelectedConfig.MinResinToKeep": "0",
                "SelectedConfig.WeeklyDomainEnabled": "false",
                "Config.AutoArtifactSalvageConfig.MaxArtifactStar": "4"
            ]
        default:
            return [:]
        }
    }
}
