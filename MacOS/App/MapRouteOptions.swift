import Carbon.HIToolbox
import Foundation

/// macOS 路线运行参数。采集槽位留空时按识别的队伍选人。
struct MapRouteOptions: Codable, Equatable, Sendable {
    struct PartyRule: Codable, Equatable, Identifiable, Sendable {
        enum Subject: String, Codable, CaseIterable { case action = "路线动作", material = "采集物目录" }
        var id = UUID()
        var subject: Subject = .action
        var matches = ""
        var team = ""
    }

    struct AvatarRule: Codable, Equatable, Identifiable, Sendable {
        enum Role: String, Codable, CaseIterable { case walking = "行走", tap = "循环短按战技", hold = "循环长按战技" }
        var id = UUID()
        var role: Role = .walking
        var names = ""
    }

    var partyName = ""
    var walkingSlot = 0
    var guardianSlot = 0
    var guardianIntervalSeconds = 0
    var guardianHold = false
    var gadgetIntervalSeconds = 0
    private var gadgetMs: Int?
    var routeAutoEat: Bool?
    var gadgetIntervalMs: Int {
        get { gadgetMs ?? gadgetIntervalSeconds * 1000 }
        set { gadgetMs = max(0, min(Int(Int32.max), newValue)); gadgetIntervalSeconds = (gadgetMs ?? 0) / 1000 }
    }
    var recoverAtStatue = false
    var nahidaSlot = 0
    var linneaSlot = 0
    var hydroSlot = 0
    var electroSlot = 0
    var anemoSlot = 0
    var pyroSlot = 0
    var miningSlot = 0
    var lootSlot = 0
    var fightStrategy = ""
    var autoPick = true
    var retryCount = 0
    var cooldownHours = 0
    var account = ""
    private var useConditions: Bool?
    private var storedPartyRules: [PartyRule]?
    private var storedAvatarRules: [AvatarRule]?
    private var recoverAtTeleportOnly: Bool?
    private var autoSprint: Bool?

    var conditionsEnabled: Bool {
        get { useConditions ?? false }
        set { useConditions = newValue }
    }

    var healOnlyAtTeleport: Bool {
        get { recoverAtTeleportOnly ?? false }
        set { recoverAtTeleportOnly = newValue }
    }

    var sprintWhileWalking: Bool {
        get { autoSprint ?? false }
        set { autoSprint = newValue }
    }

    var partyRules: [PartyRule] {
        get { storedPartyRules ?? [] }
        set { storedPartyRules = newValue }
    }

    var avatarRules: [AvatarRule] {
        get { storedAvatarRules ?? Self.defaultAvatarRules }
        set { storedAvatarRules = newValue }
    }

    static let slotKeys = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4]

    private static let defaultAvatarRules = [
        AvatarRule(role: .tap, names: "绮良良、莱依拉、茜特菈莉、芭芭拉、七七"),
        AvatarRule(role: .hold, names: "钟离"),
        AvatarRule(role: .walking, names: "迪希雅")
    ]

    func teamName(for route: MapRoute) -> String {
        let manual = partyName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard manual.isEmpty, conditionsEnabled else { return manual }
        let rules = partyRules.filter { !$0.team.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        for point in route.points where !point.action.isEmpty {
            if let match = rules.first(where: { rule in
                rule.subject == .action && !Set(Self.terms(rule.matches)).isDisjoint(with: Self.names(for: point.action))
            }) { return match.team.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        let materialRules = rules.filter { $0.subject == .material }
        let materialDirectories = Set(route.libraryPath.dropFirst().dropLast())
        let rule = materialRules.first { !materialDirectories.isDisjoint(with: Self.terms($0.matches)) }
            ?? materialRules.first { Self.terms($0.matches).contains("全部") }
        return rule?.team.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    mutating func applyAvatarRules(to team: [CombatStrategyLibrary.Avatar?], activeSlot: Int?) {
        guard conditionsEnabled else { return }
        for rule in avatarRules {
            let names = Set(Self.terms(rule.names).map { CombatStrategyLibrary.avatar(named: $0)?.name ?? $0 })
            guard let index = team.firstIndex(where: { avatar in avatar.map { names.contains($0.name) } ?? false }),
                  let avatar = team[index] else { continue }
            if rule.role == .walking, walkingSlot == 0 {
                walkingSlot = index + 1
            } else if rule.role != .walking, guardianSlot == 0 {
                let duration = rule.role == .hold ? (avatar.skillHoldCD ?? avatar.skillCD) : avatar.skillCD
                guard let duration, duration.isFinite, (1...120).contains(duration) else { continue }
                guardianSlot = index + 1
                guardianHold = rule.role == .hold
                guardianIntervalSeconds = Int(duration.rounded(.up))
            }
        }
        if walkingSlot == 0, guardianSlot > 0 { walkingSlot = activeSlot ?? 0 }
    }

    private static func terms(_ value: String) -> [String] {
        value.split(whereSeparator: { ",，、".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private static func names(for action: String) -> Set<String> {
        let title = MapRouteActions.title(action)
        return action == "nahida_collect" ? [action, title, "纳西妲采集"] : [action, title]
    }

    func actionSlot(for action: String) -> Int {
        switch action {
        case "nahida_collect": nahidaSlot
        case "linnea_mining": linneaSlot
        case "hydro_collect": hydroSlot
        case "electro_collect": electroSlot
        case "anemo_collect": anemoSlot
        case "pyro_collect": pyroSlot
        case "mining": miningSlot
        case "pick_up_collect": lootSlot
        default: 0
        }
    }
}
