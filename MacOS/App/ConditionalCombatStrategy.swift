import Foundation

/// 原版 JSON 策略的动作、条件和附加优先级，按 Windows 顺序展开。
struct ConditionalCombatStrategy: Sendable {
    struct Evaluation: Encodable, Sendable {
        struct Snapshot: Encodable, Sendable {
            let time: Double
            let sinceCheck: Double
            let active: String?
            let party: [String]
            let burstReady: [String]
            let skillCooldown: [String: Double]
            let lowHealth: Bool
        }

        struct Completed: Encodable, Sendable {
            let index: Int
            let name: String
            let time: Double
        }

        let actionNames: [String]?
        let choices: [Choice]
        let state: Snapshot
        let lastAction: Completed?
    }

    struct Choice: Encodable, Sendable {
        let id: Int
        let index: Int
        let name: String
        let character: String?
        let expression: String
    }

    struct Action: Sendable {
        let index: Int
        let name: String
        let character: String?
        let commands: [MapCombatCommands.Command]
        let ensureCast: Bool
    }

    private struct File: Decodable {
        struct Info: Decodable {
            let name: String?
            let preActions: [String]?
        }
        struct Node: Decodable {
            struct Condition: Decodable {
                let expression: String?
            }
            struct Priority: Decodable {
                let expression: String?
                let priority: Int
            }
            let index: Int?
            let name: String?
            let character: String?
            let action: String
            let condition: Condition?
            let morePriorities: [Priority]?
            let ensureCast: Bool?
        }
        let info: Info
        let actions: [Node]
    }

    let title: String
    let preActions: [[MapCombatCommands.Command]]
    let actions: [Action]
    let choices: [Choice]

    init(data: Data, fallbackTitle: String) throws {
        let decoder = JSONDecoder()
        decoder.allowsJSON5 = true
        decoder.keyDecodingStrategy = .custom { keys in
            let key = keys.last?.stringValue ?? ""
            guard let first = key.first else { return JSONKey(stringValue: key) }
            return JSONKey(stringValue: first.lowercased() + key.dropFirst())
        }
        let file = try decoder.decode(File.self, from: data)
        guard !file.actions.isEmpty else { throw MapRouteError("JSON 战斗策略中未定义任何动作。") }
        title = file.info.name.flatMap { $0.isEmpty ? nil : $0 } ?? fallbackTitle
        preActions = try (file.info.preActions ?? []).map { try CombatStrategyLibrary.normalized(MapCombatCommands.parse($0)) }

        var actions: [Action] = []
        var ladder: [(priority: Int, choice: Choice)] = []
        for (id, node) in file.actions.enumerated() {
            let displayName = node.name ?? ""
            let declared = node.character ?? ""
            let target = try MapCombatCommands.parseTarget(declared)
            let normalized = try CombatStrategyLibrary.normalized(MapCombatCommands.parse(node.action, defaultTarget: target))
            let character = declared.isEmpty ? nil : CombatStrategyLibrary.avatar(named: declared)?.name ?? declared
            let index = node.index ?? 0
            actions.append(.init(index: index, name: displayName, character: character, commands: normalized,
                                 ensureCast: node.ensureCast ?? false))
            for entry in [(index, node.condition?.expression ?? "")] + (node.morePriorities ?? []).map({ ($0.priority, $0.expression ?? "") }) {
                let choice = Choice(id: id, index: index, name: displayName, character: character, expression: entry.1)
                ladder.append((entry.0, choice))
            }
        }
        self.actions = actions
        choices = ladder.enumerated().sorted {
            if $0.element.priority == $1.element.priority { return $0.offset < $1.offset }
            return $0.element.priority < $1.element.priority
        }.map(\.element.choice)
    }

    private struct JSONKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }

        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }
}
