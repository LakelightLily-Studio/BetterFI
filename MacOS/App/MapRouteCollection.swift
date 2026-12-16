import Foundation

/// 根据同版本角色表和原版采集策略，选择可在当前队伍执行的动作。
enum MapRouteCollection {
    enum Plan {
        case script([MapCombatCommands.Command])
        case linnea(slot: Int, shots: Int, rounds: Int)
    }

    static let elements = ["hydro_collect": "Hydro", "electro_collect": "Electro",
                           "anemo_collect": "Anemo", "pyro_collect": "Pyro"]

    static func handles(_ action: String) -> Bool {
        elements[action] != nil || ["nahida_collect", "mining", "linnea_mining", "pick_up_collect"].contains(action)
    }

    static func plan(for point: MapRoutePoint, party: [CombatStrategyLibrary.Avatar?], slot override: Int) throws -> Plan {
        func slot(for name: String) -> Int? { party.firstIndex { $0?.name == name }.map { $0 + 1 } }
        func commands(_ text: String, slot: Int) throws -> [MapCombatCommands.Command] {
            try MapCombatCommands.parse(text, defaultTarget: .slot(slot))
        }
        func missing() -> MapRouteError { MapRouteError("当前队伍缺少可执行「\(MapRouteActions.title(point.action))」的角色。") }
        if let element = elements[point.action] {
            if override > 0 {
                let avatar = party.indices.contains(override - 1) ? party[override - 1] : nil
                return .script(try commands(avatar?.normalAttack == true ? "attack" : "e(wait)", slot: override))
            }
            guard let index = party.firstIndex(where: { avatar in
                avatar?.elementalType == element && (avatar?.normalAttack == true || avatar?.elementalSkill == true)
            }) else { throw missing() }
            return .script(try commands(party[index]?.normalAttack == true ? "attack" : "e(wait)", slot: index + 1))
        }
        switch point.action {
        case "nahida_collect":
            guard let chosen = override > 0 ? override : slot(for: "纳西妲") else { throw missing() }
            return .script(try commands("e(hold,wait),wait(0.8),click(middle)", slot: chosen))
        case "linnea_mining":
            guard let chosen = override > 0 ? override : slot(for: "莉奈娅") else { throw missing() }
            let (shots, rounds) = miningCounts(point.actionParameters)
            return .linnea(slot: chosen, shots: shots, rounds: rounds)
        case "mining":
            if override > 0 {
                let avatar = party.indices.contains(override - 1) ? party[override - 1] : nil
                let script = miningScripts.first { $0.names.contains(avatar?.name ?? "") }?.script ?? "e(hold,wait)"
                return .script(try commands(script, slot: override))
            }
            for entry in miningScripts {
                if let chosen = entry.names.lazy.compactMap(slot(for:)).first {
                    return .script(try commands(entry.script, slot: chosen))
                }
            }
            throw missing()
        case "pick_up_collect":
            let input = point.actionParameters.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let configured = override > 0 && party.indices.contains(override - 1) ? party[override - 1]?.name : nil
            let requests = input.isEmpty ? [configured ?? (slot(for: "枫原万叶") == nil ? "琴" : "枫原万叶")] : input
            var result: [MapCombatCommands.Command] = []
            for request in requests {
                let parts = request.split(separator: "-", maxSplits: 1).map(String.init)
                guard let name = parts.first else { continue }
                let avatar = CombatStrategyLibrary.avatar(named: name)?.name ?? name
                guard let chosen = override > 0 && (configured == nil || configured == avatar) ? override : slot(for: avatar) else { continue }
                let script = try gather(avatar: avatar, style: parts.count > 1 ? parts[1] : nil)
                result += try commands(script, slot: chosen)
            }
            guard !result.isEmpty else { throw missing() }
            return .script(result)
        default:
            throw MapRouteError("无法安排采集动作「\(point.action)」。")
        }
    }

    /// 莉奈娅路线可用两个数字，或 mines= / rounds= 列出各自的上限。
    static func miningCounts(_ input: String) -> (shots: Int, rounds: Int) {
        var shots: Int?
        var rounds: Int?
        for part in input.split(separator: ",") {
            let value = part.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if value.hasPrefix("mines="), let count = Int(value.dropFirst("mines=".count)) { shots = count }
            else if value.hasPrefix("rounds="), let count = Int(value.dropFirst("rounds=".count)) { rounds = count }
            else if let count = Int(value) {
                if shots == nil { shots = count }
                else if rounds == nil { rounds = count }
            }
        }
        let boundedShots = min(max(shots ?? 1, 1), 999)
        return (boundedShots, min(max(rounds ?? 1, boundedShots), 999))
    }

    private static func gather(avatar: String, style: String?) throws -> String {
        switch (avatar, style) {
        case ("枫原万叶", nil), ("枫原万叶", "长E"):
            return "attack(0.08),keydown(E),wait(0.8),keyup(E),attack(0.5)"
        case ("枫原万叶", "短E"):
            return "attack(0.08),keydown(E),wait(0.47),keyup(E),attack(0.5)"
        case ("琴", nil), ("琴", "短E"):
            return "wait(0.1),keydown(E),wait(0.4),moveby(1000,0),wait(0.2),moveby(1000,0),wait(0.2),moveby(1000,0),wait(0.2),moveby(1000,-3500),wait(1.8),keyup(E),wait(0.3),click(middle)"
        case ("琴", "长E"):
            let sweep = Array(repeating: "moveby(500,0),wait(0.1)", count: 32).joined(separator: ",")
            return "wait(0.1),click(middle),keydown(E),click(middle),wait(0.4),\(sweep),moveby(1000,3500),wait(1.8),keyup(E),wait(0.3),click(middle),wait(0.3)"
        default:
            throw MapRouteError("不支持「\(avatar)\(style.map { "-" + $0 } ?? "")」的聚集材料动作。")
        }
    }

    private static let miningScripts: [(names: [String], script: String)] = {
        let jumpAttack = Array(repeating: "attack(0.28),jump,wait(0.8)", count: 4).joined(separator: ",")
        return [
            (["莉奈娅"], "moveby(0,2000),wait(0.5),charge(0.6),wait(0.5),click(middle),wait(0.1)"),
            (["爱诺"], "attack(0.8)"), (["诺艾尔"], "attack(1.25)"),
            (["玛薇卡"], "attack(0.20),j,wait(0.5),attack(0.6)"),
            (["迪希雅"], "attack(0.6),mousedown,wait(2.1),mouseup,j"),
            (["娜维娅"], "attack(1.25)"), (["辛焱", "重云"], jumpAttack),
            (["荒泷一斗"], "attack(0.1),charge(1.9),j,wait(0.5),attack(0.2)"),
            (["基尼奇", "菲米尼", "卡维", "优菈", "嘉明"], jumpAttack), (["多莉"], "attack(2.0)"),
            (["北斗"], jumpAttack),
            (["早柚"], Array(repeating: "attack(0.23),j,wait(0.6)", count: 4).joined(separator: ",")),
            (["迪卢克"], "charge(3.15),j"), (["坎蒂丝", "雷泽"], "e(hold,wait)"),
            (["凝光"], "attack(4.0)"), (["钟离"], "e(hold,wait)")
        ]
    }()
}
