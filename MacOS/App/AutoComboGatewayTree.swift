import Foundation

/// 接收原版建树工具调用，维护打开的分组及撤销记录，结果仍交给 AutoComboPlan 校验。
struct AutoComboGatewayTree {
    private struct State {
        var root: [String: Any]?
        var open: [[String: Any]] = []
        var manualCooldown: [String: Double] = [:]
    }

    private var state: State
    private let initial: State
    private var history: [State] = []
    private let party: Set<String>
    private let fallback: Bool
    private(set) var completed = false

    init(party: [String], fallback: Bool) {
        let initial = fallback ? State(root: nil, open: [["type": "sequence", "children": []]]) : State()
        self.initial = initial
        state = initial
        self.party = Set(party)
        self.fallback = fallback
    }

    var root: [String: Any]? { completed ? state.root : nil }
    var cooldowns: [String: Double] { state.manualCooldown }

    mutating func call(_ name: String, arguments: [String: Any]) throws -> String {
        guard !completed, history.count < 180 else { throw MapRouteError("行为树已完成或操作过多。") }
        let previous = state
        switch name.lowercased() {
        case "undo":
            if let previous = history.popLast() { state = previous }
            return "已撤销。"
        case "resettree":
            history.removeAll()
            state = initial
            return "已重置。"
        case "end":
            try close()
        case "buildtree":
            while !state.open.isEmpty { try close() }
            guard state.root != nil else { throw MapRouteError("行为树为空。") }
            completed = true
        case "setmanualskillcd":
            guard !fallback, let avatar = arguments["avatarName"] as? String, party.contains(avatar),
                  let seconds = arguments["seconds"] as? Double, seconds.isFinite, (0...120).contains(seconds) else {
                throw MapRouteError("手动冷却参数无效。")
            }
            state.manualCooldown[avatar] = seconds
        default:
            guard let tool = Self.catalog.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }),
                  !fallback || tool.basic else { throw MapRouteError("当前建树阶段不支持该操作。") }
            var node: [String: Any] = ["type": tool.type]
            if !tool.group || tool.repeatParameter != nil {
                guard let avatar = arguments["avatarName"] as? String, party.contains(avatar) else {
                    throw MapRouteError("请使用当前队伍中的角色名。")
                }
                node["avatar"] = avatar
            }
            if let hold = arguments["hold"] as? Bool { node["hold"] = hold }
            if let seconds = arguments["seconds"] as? Double { node["seconds"] = seconds }
            if let direction = arguments["direction"] as? String { node["direction"] = direction }
            if let times = arguments["times"] as? Int { node["count"] = times }
            if tool.group {
                guard state.open.count < 12, state.root == nil else { throw MapRouteError("行为树层数过深或已有根节点。") }
                node["children"] = []
                state.open.append(node)
            } else {
                try attach(node)
            }
        }
        history.append(previous)
        return completed ? "行为树已构建。" : "已更新行为树。当前打开层数：\(state.open.count)。"
    }

    private mutating func close() throws {
        guard let node = state.open.last, let children = node["children"] as? [[String: Any]], !children.isEmpty else {
            throw MapRouteError("没有可结束的非空分组。")
        }
        state.open.removeLast()
        try attach(node)
    }

    private mutating func attach(_ node: [String: Any]) throws {
        if let index = state.open.indices.last {
            var children = state.open[index]["children"] as? [[String: Any]] ?? []
            children.append(node)
            state.open[index]["children"] = children
        } else {
            guard state.root == nil else { throw MapRouteError("行为树只能有一个根节点。") }
            state.root = node
        }
    }

    private struct Tool {
        let name: String
        let type: String
        var fields: [String: String] = [:]
        var group = false
        var basic = false
        var repeatParameter: String?
    }

    private static let catalog: [Tool] = [
        .init(name: "Sequence", type: "sequence", group: true),
        .init(name: "Selector", type: "selector", group: true),
        .init(name: "ParallelAll", type: "parallelAll", group: true),
        .init(name: "ParallelOne", type: "parallelOne", group: true),
        .init(name: "UseSkill", type: "useSkill", fields: ["hold": "boolean"]),
        .init(name: "UseSkillIfReady", type: "useSkillIfReady", fields: ["hold": "boolean"]),
        .init(name: "UseBurst", type: "useBurst"),
        .init(name: "UseBurstIfReady", type: "useBurstIfReady"),
        .init(name: "IsSkillReady", type: "isSkillReady"),
        .init(name: "IsBurstReady", type: "isBurstReady"),
        .init(name: "Attack", type: "attack", basic: true),
        .init(name: "Charge", type: "charge", basic: true),
        .init(name: "Jump", type: "jump", basic: true),
        .init(name: "Walk", type: "walk", fields: ["direction": "string", "seconds": "number"], basic: true),
        .init(name: "Dash", type: "dash", fields: ["seconds": "number"], basic: true),
        .init(name: "UseSkillIfReadyThenDoActionsByDuration", type: "skillThenActions",
              fields: ["hold": "boolean", "seconds": "number"], group: true, repeatParameter: "seconds"),
        .init(name: "UseSkillIfReadyThenDoActionsByCount", type: "skillThenActions",
              fields: ["hold": "boolean", "times": "integer"], group: true, repeatParameter: "times"),
        .init(name: "UseBurstIfReadyThenDoActionsByDuration", type: "burstThenActions",
              fields: ["seconds": "number"], group: true, repeatParameter: "seconds"),
        .init(name: "UseBurstIfReadyThenDoActionsByCount", type: "burstThenActions",
              fields: ["times": "integer"], group: true, repeatParameter: "times")
    ]

    static func tools(fallback: Bool) -> [[String: Any]] {
        func schema(_ name: String, _ fields: [String: String]) -> [String: Any] {
            ["type": "function", "function": ["name": name,
                "parameters": ["type": "object", "properties": fields.mapValues { ["type": $0] },
                               "required": fields.keys.sorted(), "additionalProperties": false]]]
        }
        var result = catalog.filter { !fallback || $0.basic }.map { tool in
            var fields = tool.fields
            fields["name"] = "string"
            if !tool.group || tool.repeatParameter != nil { fields["avatarName"] = "string" }
            return schema(tool.name, fields)
        }
        result += ["End", "BuildTree", "Undo", "ResetTree"].map { schema($0, [:]) }
        if !fallback { result.append(schema("SetManualSkillCd", ["avatarName": "string", "seconds": "number"])) }
        return result
    }
}
