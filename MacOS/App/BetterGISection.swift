/// 与 Windows 主窗口同序的导航入口。
enum BetterGISection: String, Hashable {
    case launch = "启动"
    case triggers = "实时触发"
    case soloTasks = "独立任务"
    case plans = "任务计划"
    case newRoutine = "新一条龙"
    case history = "执行记录"
    case accounts = "账户"
    case accountRecords = "狛荷屋(test)"
    case routine = "一条龙"
    case dispatcher = "调度器"
    case scripts = "JS 脚本"
    case tracking = "地图追踪"
    case playback = "录制回放"
    case controls = "辅助操控"
    case macros = "按键宏"
    case instrument = "自动演奏"
    case overlay = "悬浮小窗"
    case shortcuts = "快捷键"
    case notifications = "通知"
    case plugins = "插件"
    case settings = "设置"

    static let primary: [Self] = [.launch, .triggers, .soloTasks, .plans, .newRoutine, .history, .accounts, .accountRecords, .routine]
    static let automation: [Self] = [.dispatcher, .scripts, .tracking, .playback]
    static let tools: [Self] = [.controls, .macros, .instrument, .overlay, .shortcuts, .notifications]
    static let footer: [Self] = [.plugins, .settings]

    var symbol: String {
        switch self {
        case .launch: "play.circle"
        case .triggers: "timer"
        case .soloTasks: "checklist"
        case .plans: "point.3.connected.trianglepath.dotted"
        case .newRoutine, .routine: "tortoise"
        case .history: "clock.arrow.circlepath"
        case .accounts: "person.crop.circle"
        case .accountRecords: "archivebox"
        case .dispatcher: "rectangle.3.group"
        case .scripts: "doc.text"
        case .tracking: "map"
        case .playback: "record.circle"
        case .controls: "gamecontroller"
        case .macros: "keyboard"
        case .instrument: "music.note"
        case .overlay: "pip"
        case .shortcuts: "bolt"
        case .notifications: "bell"
        case .plugins: "puzzlepiece.extension"
        case .settings: "gearshape"
        }
    }
}
