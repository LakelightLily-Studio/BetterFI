import Foundation

/// 自动连招的队伍会话。模型返回声明式行为树，只能选择受支持的游戏动作。
struct AutoComboPlan: Sendable {
    enum Composite: String, Decodable, Sendable {
        case sequence, selector, parallelAll, parallelOne
    }

    enum Skill: String, Decodable, Sendable {
        case elemental, burst
    }

    enum Repetition: Sendable {
        case count(Int)
        case duration(Duration)
    }

    indirect enum Node: Sendable {
        case group(Composite, [Node])
        case ready(Skill, String)
        case inputs([MapCombatCommands.Command])
        case cast(Skill, String, hold: Bool, requireReady: Bool, followUp: [Node], repeatBy: Repetition?)
    }

    let party: [String]
    let main: Node
    let fallback: Node
    let manualCooldowns: [String: Double]

    var text: String {
        "队伍  " + party.joined(separator: "、") + "\n\n主树\n" + Self.describe(main, level: 0)
            + "\n\n兜底树\n" + Self.describe(fallback, level: 0)
    }

    private static func describe(_ node: Node, level: Int) -> String {
        let indent = String(repeating: "  ", count: level)
        switch node {
        case .group(let type, let children):
            return indent + type.rawValue + "\n" +
                children.map { describe($0, level: level + 1) }.joined(separator: "\n")
        case .ready(let skill, let avatar):
            return indent + avatar + " · " + (skill == .elemental ? "战技就绪" : "爆发就绪")
        case .inputs(let commands):
            return indent + commands.map { command in
                let name = switch command.target {
                case .avatar(let avatar): avatar
                case .current: "当前角色"
                case .slot(let slot): "槽位 \(slot)"
                }
                let operation = switch command.action {
                case .attack: "普攻"
                case .charge: "重击"
                case .movement(let directions, _): "行走 \(directions.uppercased())"
                case .dash: "冲刺"
                case .jump: "跳跃"
                default: "操作"
                }
                return name + " · " + operation
            }.joined(separator: "\n" + indent)
        case .cast(let skill, let avatar, let hold, let requireReady, let children, _):
            let label = avatar + " · " + (skill == .elemental ? (hold ? "长按战技" : "战技") : "爆发")
                + (requireReady ? "（就绪时）" : "")
            return indent + label + (children.isEmpty ? "" : "\n" + children.map {
                describe($0, level: level + 1)
            }.joined(separator: "\n"))
        }
    }

    init(data: Data, party: [String]) throws {
        let decoder = JSONDecoder()
        decoder.allowsJSON5 = true
        let file = try decoder.decode(File.self, from: data)
        guard !party.isEmpty else { throw MapRouteError("建树前需要识别到队伍。") }
        var nodeCount = 0
        let allowed = Set(party)
        main = try file.main.node(party: allowed, depth: 0, count: &nodeCount)
        fallback = try file.fallback.node(party: allowed, depth: 0, count: &nodeCount)
        var overrides: [String: Double] = [:]
        for (name, seconds) in file.manualCooldowns ?? [:] {
            guard allowed.contains(name), seconds.isFinite, (0...120).contains(seconds) else {
                throw MapRouteError("连招树使用了无效的角色冷却配置。")
            }
            overrides[name] = seconds
        }
        manualCooldowns = overrides
        self.party = party
    }

    private struct File: Decodable {
        let main: NodeDescription
        let fallback: NodeDescription
        let manualCooldowns: [String: Double]?
    }

    private struct NodeDescription: Decodable {
        let type: String
        let avatar: String?
        let hold: Bool?
        let direction: String?
        let seconds: Double?
        let count: Int?
        let children: [NodeDescription]?

        func node(party: Set<String>, depth: Int, count nodeCount: inout Int) throws -> Node {
            nodeCount += 1
            guard depth < 12, nodeCount <= 128 else { throw MapRouteError("自动连招行为树过大。") }
            if let group = Composite(rawValue: type) {
                guard let children, !children.isEmpty else { throw MapRouteError("连招行为树中的组缺少子节点。") }
                return .group(group, try children.map { try $0.node(party: party, depth: depth + 1, count: &nodeCount) })
            }
            guard let avatar, party.contains(avatar) else {
                throw MapRouteError("连招行为树引用了不在当前队伍的角色。")
            }
            let duration = try validDuration(seconds ?? 1)
            switch type {
            case "isSkillReady": return .ready(.elemental, avatar)
            case "isBurstReady": return .ready(.burst, avatar)
            case "attack", "charge", "walk", "dash", "jump":
                let operation = type == "walk" ? "walk(\(direction ?? ""),\(duration))" : "\(type)(\(duration))"
                guard type != "walk" || ["w", "a", "s", "d"].contains(direction ?? "") else {
                    throw MapRouteError("连招行为树填写了无效的行走方向。")
                }
                let commands = try MapCombatCommands.parse(operation, defaultTarget: .avatar(avatar))
                return .inputs(commands)
            case "useSkill", "useSkillIfReady", "useBurst", "useBurstIfReady",
                 "skillThenActions", "burstThenActions":
                let skill: Skill = type.contains("Burst") || type.hasPrefix("burst") ? .burst : .elemental
                let followUp = try (children ?? []).map { try $0.node(party: party, depth: depth + 1, count: &nodeCount) }
                var repetition: Repetition?
                if type.hasSuffix("ThenActions") {
                    guard !followUp.isEmpty else { throw MapRouteError("连续动作节点缺少操作。") }
                    if let count {
                        guard (1...20).contains(count) else { throw MapRouteError("连招循环次数超出范围。") }
                        repetition = .count(count)
                    } else if seconds != nil {
                        repetition = .duration(.seconds(duration))
                    } else {
                        throw MapRouteError("连续动作节点必须指定循环时间或次数。")
                    }
                }
                return .cast(skill, avatar, hold: hold ?? false,
                             requireReady: type.hasSuffix("IfReady") || repetition != nil,
                             followUp: followUp, repeatBy: repetition)
            default:
                throw MapRouteError("未知自动连招行为「\(type)」。")
            }
        }

        private func validDuration(_ value: Double) throws -> Double {
            guard value.isFinite, (0.05...20).contains(value) else {
                throw MapRouteError("连招动作时长超出范围。")
            }
            return value
        }
    }
}
