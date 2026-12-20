import Foundation

/// 原生钓鱼独立偏好。材料 ID 对应游戏物品，0 代表保持游戏内当前选择。
enum FaritoneBait: Int, CaseIterable, Sendable {
    case current = 0, fruit = 111023, red = 111024, worm = 111025, fly = 111026, glow = 111027
    case dew = 111028, sour = 111030, maintenance = 111031, spinel = 111033, ember = 111034
    case berry = 111035, clear = 111036, glimmer = 111037

    /// 下拉框和任务日志共用的鱼饵名。
    var title: String {
        switch self {
        case .current: "沿用当前鱼饵"
        case .fruit: "果酿饵"
        case .red: "赤糜饵"
        case .worm: "蠕虫假饵"
        case .fly: "飞蝇假饵"
        case .glow: "荧草饵"
        case .dew: "甘露饵"
        case .sour: "酸桔饵"
        case .maintenance: "维护机关频闪诱饵"
        case .spinel: "澄晶果粒饵"
        case .ember: "温火饵"
        case .berry: "槲梭饵"
        case .clear: "清白饵"
        case .glimmer: "闪烁饵"
        }
    }
}

/// 仅接受 Faritone 返回的控件和材料绑定，不包含屏幕坐标或识图数据。
struct FaritoneFishing: Decodable, Sendable {
    enum Phase: String, Decodable, Sendable { case world, prepare, ready, bait, waiting, bite, unknown }
    struct Control: Decodable, Sendable {
        let name: String
        let enabled: Bool
        let action: String?
        let bait_id: Int?
        let token: String?
    }
    let phase: Phase
    let selected_bait: Int?
    let controls: [Control]

    /// 实机对照用的阶段摘要，只包含页面、控件和物品标识。
    func summary(pages: [String]) -> String {
        let rows = controls.map { row in
            let item = row.bait_id.map { "#\($0)" } ?? ""
            return row.name + item + "=" + (row.action ?? "?") + (row.enabled ? "" : "(禁用)")
        }
        return "钓鱼原生状态 \(pages.joined(separator: ",")) · \(phase.rawValue) · 已选 \(selected_bait ?? 0) · \(rows.joined(separator: ","))"
    }

    /// 要求唯一目标，不把缺货、禁用或没有有效令牌的控件当作可操作对象。
    func token(for action: String, bait: FaritoneBait) -> String? {
        let matches = controls.filter { $0.action == action && (action != "select_bait" || $0.bait_id == bait.rawValue) }
        guard matches.count == 1, let row = matches.first, row.enabled,
              let token = row.token, UUID(uuidString: token) != nil else { return nil }
        return token
    }
}

/// 主界面活动节点，只读取原生控件的名字、位置和可用性。
struct FishingHUDNode: Decodable, Sendable {
    let name: String
    let index: Int
    let components: [String]?
    let button: Bool?
}

/// 单次钓鱼会话。先等待实际状态变化，再继续下一步，不重发已受理的动作。
struct FaritoneFishingProgress {
    let bait: FaritoneBait
    let biteTimeout: Duration
    private(set) var submitted = Set<String>()
    private var pending: (action: String, since: ContinuousClock.Instant)?
    private var waitingSince: ContinuousClock.Instant?
    private var readySince: ContinuousClock.Instant?

    init(bait: FaritoneBait, biteTimeout: Duration) {
        self.bait = bait
        self.biteTimeout = biteTimeout
    }

    /// 将执行请求与页面观察分离，便于离线回放。
    enum Step: Equatable {
        case enter, cast, press(String), wait(String)
    }

    mutating func accepted(_ action: String, now: ContinuousClock.Instant = .now) {
        submitted.insert(action)
        pending = (action, now)
    }

    /// 第三槽消失只代表已抛竿，不能据此提竿。过场后要连续确认动作栏才能短按。
    mutating func mainHUD(_ phase: FaritoneFishing.Phase, now: ContinuousClock.Instant = .now) throws -> Step {
        if phase != .ready { readySince = nil }
        if phase == .unknown, pending == nil { throw MapRouteError("钓鱼动作栏已消失，停止操作。") }
        let step = try next(FaritoneFishing(phase: phase, selected_bait: nil, controls: []), now: now)
        guard phase == .ready, pending == nil else { return step }
        guard waitingSince == nil, !submitted.contains("cast") else {
            throw MapRouteError("已恢复抛竿状态，本轮结束，未重复抛竿。")
        }
        guard bait == .current || submitted.contains("confirm_bait") else {
            throw MapRouteError("尚未确认指定鱼饵，未自动抛竿。")
        }
        if let readySince, now - readySince >= .milliseconds(250) { return .cast }
        readySince = readySince ?? now
        return .wait("已进入钓鱼，正在确认抛竿按钮…")
    }

    /// 根据插件返回的阶段和指定鱼饵决定唯一允许的下一步。
    mutating func next(_ state: FaritoneFishing, now: ContinuousClock.Instant = .now) throws -> Step {
        if let pending {
            // 弹窗没有选中标记时允许手动确认。必须回到准备页并读到目标材料才能继续。
            if pending.action == "select_bait" || pending.action == "confirm_bait", state.phase == .prepare {
                guard state.selected_bait == bait.rawValue else {
                    guard now - pending.since < .seconds(5) else {
                        throw MapRouteError("准备页未确认装备「\(bait.title)」，未开始钓鱼。")
                    }
                    return .wait("正在核对准备页的「\(bait.title)」…")
                }
                guard !submitted.contains("start") else { throw MapRouteError("已提交过开始钓鱼，未重复点击。") }
                submitted.insert("confirm_bait")
                self.pending = nil
                return .press("start")
            }
            let changed: Bool = switch pending.action {
            case "enter": state.phase != .world && state.phase != .unknown
            case "start": [.ready, .bait, .waiting, .bite].contains(state.phase)
            case "cast": [.waiting, .bite].contains(state.phase)
            case "open_bait": state.phase == .bait
            case "select_bait": state.phase == .bait && state.selected_bait == bait.rawValue
            case "confirm_bait": [.prepare, .ready, .waiting, .bite].contains(state.phase)
            default: false
            }
            guard changed else {
                if pending.action == "select_bait", state.phase == .bait, state.selected_bait == nil {
                    guard now - pending.since < .seconds(30) else { throw MapRouteError("未能确认选中的「\(bait.title)」，已停止。") }
                    return .wait("请在游戏内核对「\(bait.title)」并点击确认，正在等待准备页回读。")
                }
                guard now - pending.since < .seconds(5) else { throw MapRouteError("钓鱼操作后未确认界面变化，已停止，未重复点击。") }
                return .wait("正在等待原神确认钓鱼操作…")
            }
            self.pending = nil
        }
        let action: String
        switch state.phase {
        case .world:
            guard submitted.isEmpty, waitingSince == nil else { throw MapRouteError("已离开钓鱼界面。") }
            return .enter
        case .prepare:
            // 7.3 的准备页可以直接选饵。确认后返回准备页，再按一次开始。
            let canReplace = state.controls.contains { $0.action == "open_bait" }
            action = bait != .current && !submitted.contains("confirm_bait") && canReplace ? "open_bait" : "start"
        case .ready:
            if bait == .current || submitted.contains("confirm_bait") {
                return .wait("请手动瞄准并抛竿，正在等待上钩信号。")
            }
            action = "open_bait"
        case .bait:
            guard bait != .current else { return .wait("请手动选择并确认鱼饵，或指定目标鱼饵后重试。") }
            action = state.selected_bait == bait.rawValue ? "confirm_bait" : "select_bait"
        case .waiting:
            if waitingSince == nil { waitingSince = now }
            if let waitingSince, now - waitingSince >= biteTimeout { throw MapRouteError("等待上钩超时，未自动收竿。") }
            return .wait("正在等待原生上钩提示…")
        case .bite: action = "lift"
        case .unknown: return .wait("暂时无法确认钓鱼阶段，未操作。")
        }
        guard !submitted.contains(action) else { throw MapRouteError("钓鱼界面返回先前阶段，已停止以避免重复操作。") }
        return .press(action)
    }
}

/// 原生可钓鱼模型与角色的相对距离。只使用已核对饵料标签的鱼类。
struct FaritonePondFish: Decodable, Sendable {
    let model: String
    let dx, dy, dz: Double

    /// 根据 MonsterExcelConfigData、FeatureTagGroupExcelConfigData、FishBaitExcelConfigData 的关联归类。
    var bait: FaritoneBait? {
        let parts = model.hasSuffix("(Clone)") ? model.dropLast(7).split(separator: "_") : []
        guard parts.count == 6, parts.prefix(3) == ["Animal", "Fishable", "Maritime"],
              parts.suffix(2).allSatisfy({ $0.count == 2 && UInt8($0) != nil }) else { return nil }
        switch parts[3] {
        case "Heliobatis": return .fruit
        case "Aspidorhynchus": return .red
        case "Cheirolepis", "Namazu": return .fly
        case "Doryaspis": return .worm
        case "Batdiodan", "Apsva": return .dew
        case "Coeur": return .sour
        case "MachinaIustitia": return .maintenance
        case "DragonStatue": return .ember
        case "Molidae": return .spinel
        case "HatchetFish": return .berry
        case "Macropinna", "Somniosus": return .clear
        default: return nil
        }
    }

    /// 与 Faritone 的提瓦特地图投影一致，Unity +Z 对应地图航向 180°。
    var heading: Double { (atan2(dx, dz) * 180 / .pi + 180).truncatingRemainder(dividingBy: 360) }

    /// 只在当前视野前方小范围转向，优先匹配所用鱼饵且转角最小的鱼。
    static func target(_ fish: [Self], bait: FaritoneBait, facing: Double) -> Self? {
        guard (0..<360).contains(facing), fish.count <= 32, bait != .current else { return nil }
        func angle(_ fish: Self) -> Double { abs(MapRouteCalibration.angleDifference(fish.heading, facing)) }
        return fish.filter {
            $0.bait == bait && abs($0.dy) <= 5 && (1...14).contains(hypot($0.dx, $0.dz)) && angle($0) <= 35
        }.min { angle($0) < angle($1) }
    }
}
