import Foundation

/// 一个路线点的坐标使用原版游戏坐标系，编辑器的标识与文件中的 id 独立。
struct MapRoutePoint: Identifiable, Sendable {
    let id = UUID()
    private(set) var fields: [String: MapRouteValue]

    init(fields: [String: MapRouteValue]) {
        self.fields = fields
    }

    init(x: Double, y: Double, type: String = "path") {
        fields = ["x": .number(x), "y": .number(y), "type": .string(type), "move_mode": .string("walk")]
    }

    var x: Double {
        get { fields["x"]?.number ?? .nan }
        set { fields["x"] = .number(newValue) }
    }

    var y: Double {
        get { fields["y"]?.number ?? .nan }
        set { fields["y"] = .number(newValue) }
    }

    var type: String {
        get { fields["type"]?.string ?? "path" }
        set { fields["type"] = .string(newValue) }
    }

    var moveMode: String {
        get { fields["move_mode"]?.string ?? "walk" }
        set { fields["move_mode"] = .string(newValue) }
    }

    var isGroundTravel: Bool { ["walk", "run", "dash"].contains(moveMode) }

    /// 起跳、攀爬前保留踏板余量。连续跑步仍是地面移动。
    func faritoneRadius(before next: MapRoutePoint?) -> Double {
        if !isGroundTravel { return type == "target" ? 0.5 : 4 }
        if type == "path", let next, next.type != "teleport", next.type != "orientation",
           ["fly", "climb", "jump"].contains(next.moveMode) { return 4 }
        return 0.1
    }

    var pickupCountText: String {
        get {
            guard let n = (fields["point_ext_params"]?.object?["pickup_count"] ?? fields["pickup_count"])?.number,
                  let exact = Int(exactly: n) else { return "" }
            return String(exact)
        }
        set {
            guard newValue.isEmpty || (1...999).contains(Int(newValue) ?? 0) else { return }
            var ext = fields["point_ext_params"]?.object ?? [:]
            fields["pickup_count"] = nil
            ext["pickup_count"] = Int64(newValue).map(MapRouteValue.integer)
            fields["point_ext_params"] = ext.isEmpty ? nil : .object(ext)
        }
    }

    // Only an explicit per-point count enables the shortcut. Never split a
    // route title's total between points, or silently drop an unknown item.
    func pickupGoal(allowed: [String]) -> [String: Int] {
        guard isGroundTravel, ["path", "target"].contains(type), action.isEmpty, !allowed.isEmpty else { return [:] }
        let ext = fields["point_ext_params"]?.object
        func count(_ value: MapRouteValue?) -> Int? {
            guard let n = value?.number, let exact = Int(exactly: n), (1...999).contains(exact) else { return nil }
            return exact
        }
        if let raw = ext?["pickup_counts"] ?? fields["pickup_counts"] {
            guard let items = raw.object, !items.isEmpty else { return [:] }
            var result: [String: Int] = [:]
            for (name, item) in items {
                guard allowed.contains(name), let n = count(item) else { return [:] }
                result[name] = n
            }
            return result
        }
        guard allowed.count == 1, let n = count(ext?["pickup_count"] ?? fields["pickup_count"]) else { return [:] }
        return [allowed[0]: n]
    }

    var action: String {
        get { fields["action"]?.string ?? "" }
        set { fields["action"] = .string(newValue) }
    }

    var actionParameters: String {
        get { fields["action_params"]?.string ?? "" }
        set { fields["action_params"] = .string(newValue) }
    }

    var isEliteFight: Bool {
        let tag = fields["point_ext_params"]?.object?["monster_tag"]?.string ?? ""
        return tag == "elite" || tag == "legendary"
    }

    /// 没有全路线开关时，内联路线可直接为单个点位指定拾取模式。
    var splitsMonsterLoot: Bool? {
        guard case .bool(let enabled) = fields["point_ext_params"]?.object?["enable_monster_loot_split"] else { return nil }
        return enabled
    }

    /// 原版按指定原因启用大地图定位。地图中心只用于缩小下一帧小地图搜索范围。
    func usesBigMapFallback(for reason: String) -> Bool {
        let recovery = fields["point_ext_params"]?.object?["misidentification"]?.object
        guard recovery?["handling_mode"]?.string == "mapRecognition" else { return false }
        let reasons = recovery?["type"]?.array?.compactMap(\.string) ?? ["unrecognized"]
        return reasons.contains(reason)
    }
}
