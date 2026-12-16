import Foundation

/// 读取原版 snake_case 路线 JSON，并把编辑后的字段合并回原始结构。
struct MapRoute: Sendable {
    private var fields: [String: MapRouteValue]
    private var info: [String: MapRouteValue]
    var points: [MapRoutePoint]
    var libraryPath: [String] = []

    init() {
        fields = [:]
        info = ["name": .string("未命名路线"), "type": .string("collect"),
                "map_name": .string("Teyvat"), "map_match_method": .string("TemplateMatch")]
        points = []
    }

    init(data: Data) throws {
        let decoder = JSONDecoder()
        decoder.allowsJSON5 = true
        fields = try decoder.decode([String: MapRouteValue].self, from: data)
        guard let positions = fields.removeValue(forKey: "positions")?.array else {
            throw MapRouteError("路线文件缺少 positions 数组。")
        }
        info = fields.removeValue(forKey: "info")?.object ?? [:]
        points = try positions.enumerated().map { index, position in
            guard let object = position.object else {
                throw MapRouteError("第 \(index + 1) 个路线点格式错误。")
            }
            return MapRoutePoint(fields: object)
        }
        try validateCoordinates()
    }

    var name: String {
        get { info["name"]?.string ?? "未命名路线" }
        set { info["name"] = .string(newValue) }
    }

    var description: String { info["description"]?.string ?? "" }

    var isCollectionRoute: Bool { info["type"]?.string == "collect" }

    var mapName: String {
        get { info["map_name"]?.string ?? MapRouteScene.teyvat.rawValue }
        set { info["map_name"] = .string(newValue) }
    }

    var matchingMethod: String {
        get { info["map_match_method"]?.string ?? "TemplateMatch" }
        set { info["map_match_method"] = .string(newValue) }
    }

    var config: [String: MapRouteValue] { fields["config"]?.object ?? [:] }
    /// 只取明确列出的名称或目录、标题中的完整物品名。无法识别时保持空名单。
    func pickupNames(known: Set<String>) -> Set<String> {
        if config["realtime_triggers"]?.object?["AutoPick"] == .bool(false) { return [] }
        if let explicit = config["pickup_names"] {
            let names = explicit.array?.compactMap { $0.string?.trimmingCharacters(in: .whitespacesAndNewlines) } ?? []
            return Set(names.filter { !$0.isEmpty && $0.utf16.count <= 64 })
        }
        func matches(_ value: String) -> Set<String> {
            let tokens = value.prefix { $0 != "@" }.split {
                $0.isWhitespace || "-_—·、,，+＋&＆/|【】[]（）()".contains($0)
            }.map(String.init)
            return known.intersection(tokens)
        }
        let title = matches(name)
        if !title.isEmpty { return title }
        if let file = libraryPath.last {
            let items = matches((file as NSString).deletingPathExtension)
            if !items.isEmpty { return items }
        }
        for directory in libraryPath.dropLast().reversed() {
            let items = matches(directory)
            if !items.isEmpty { return items }
        }
        return []
    }

    func splitsMonsterLoot(at point: MapRoutePoint) -> Bool {
        if case .bool(let enabled) = info["enable_monster_loot_split"] { return enabled }
        return point.splitsMonsterLoot ?? false
    }

    /// 传送点开启新的一段。用原索引报告进度和失败点位。
    var segments: [Range<Int>] {
        guard !points.isEmpty else { return [] }
        let starts = [0] + points.indices.dropFirst().filter { points[$0].type == "teleport" }
        return zip(starts, Array(starts.dropFirst()) + [points.count]).map { $0..<$1 }
    }

    /// 写入前验证坐标，避免将编辑器中的无效数字写回原文件。
    func encoded() throws -> Data {
        try validateCoordinates()
        var output = fields
        output["info"] = .object(info)
        output["positions"] = .array(points.map { .object($0.fields) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(output)
    }

    func validateCoordinates() throws {
        if let index = points.firstIndex(where: { !$0.x.isFinite || !$0.y.isFinite }) {
            throw MapRouteError("第 \(index + 1) 个路线点的坐标无效。")
        }
    }
}
