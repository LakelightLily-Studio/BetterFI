/// 对照 Windows ViewModel 的初始状态，为尚未移植的页面提供占位展示值。
enum WindowsPageDefaults {
    static func values(for page: String) -> [String: String] {
        switch page {
        case "MusicPage":
            return [
                "ViewModel.MusicFolderDisplayText": "尚未选择曲谱目录",
                "ViewModel.SelectedFormatFilter": "全部格式",
                "ViewModel.SelectedInstrumentFilter": "全部乐器",
                "ViewModel.HasMusicItems": "false",
                "ViewModel.LibraryStatusText": "尚未选择有效的曲谱目录",
                "ViewModel.CurrentTimeText": "00:00",
                "ViewModel.TotalTimeText": "00:00",
                "ViewModel.CurrentTrackName": "未播放",
                "ViewModel.PlayPauseSymbol": "Play24",
                "ViewModel.PlaybackModeSymbol": "ArrowWrap20",
                "ViewModel.InputModeDisplayText": "后台",
                "ViewModel.UseBackgroundInput": "true"
            ]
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
