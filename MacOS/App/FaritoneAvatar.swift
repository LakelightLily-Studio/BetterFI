import Foundation

struct FaritoneAvatar: Decodable, Sendable {
    enum Source: String, Decodable, Sendable { case hud, unavailable }

    struct Health: Decodable, Sendable {
        let source: Source
        let current, maximum: Int?
        let ratio: Double?
        let low, alive: Bool?

        var valid: Bool {
            switch source {
            case .hud:
                guard let current, let maximum, maximum > 0, (0...maximum).contains(current),
                      let ratio, abs(Double(current) / Double(maximum) - ratio) < 0.000001 else { return false }
            case .unavailable:
                return current == nil && maximum == nil && ratio == nil && alive == nil && low == nil
            }
            guard let ratio, (0...1).contains(ratio) else { return false }
            return alive == (ratio > 0) && low == nil
        }

        var needsRecovery: Bool { source == .hud && alive == true && (ratio ?? 1) <= 0.3 }
    }

    struct Cooldown: Decodable, Sendable {
        let source: Source
        let seconds: Double?

        var valid: Bool {
            guard let seconds else { return source == .unavailable }
            return source == .hud && (0...600).contains(seconds)
        }
    }

    struct Burst: Decodable, Sendable {
        let cooldown: Cooldown
        let source: Source
        let ready, energy_full: Bool?
        let energy, energy_ratio: Double?

        var valid: Bool {
            cooldown.valid && cooldown.source == .unavailable && source == .unavailable && ready == nil &&
                energy_full == nil && energy == nil && energy_ratio == nil
        }
    }

    struct Member: Decodable, Sendable {
        let slot: Int
        let name, identity: String
        let health: Health
        let skill: Cooldown
        let game_skill_seconds: Double?
        let burst: Burst
    }

    struct Gadget: Decodable, Sendable {
        let key_z, usable: Bool?
        let icon: String?
    }

    struct Event: Decodable, Sendable {
        let kind: String
        let slot: Int
    }

    let version, ttl_ms: Int
    let uptime_ms, seq: UInt64
    let scene_id, active_slot: Int?
    let ready: Bool
    let actor, reason: String?
    let token, scope, active_slot_source: String?
    let members: [Member]
    let gadget: Gadget?
    let events: [Event]

    static var uptime: UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1_000_000 }

    func valid(at now: UInt64) -> Bool {
        guard version == 2, ready, seq > 0, scope == "visible_hud", active_slot_source == "matched_object_tag",
              (1...250).contains(ttl_ms), now >= uptime_ms,
              now - uptime_ms <= UInt64(ttl_ms), let scene_id, scene_id != 0,
              (1...4).contains(members.count), let active_slot, (1...members.count).contains(active_slot),
              members[active_slot - 1].identity == actor, Set(members.map(\.identity)).count == members.count else { return false }
        return members.enumerated().allSatisfy { index, member in
            member.slot == index + 1 && (1...64).contains(member.identity.utf16.count) && !member.name.isEmpty
                && (member.slot == active_slot || (member.health.source == .unavailable && member.skill.source == .unavailable))
                && (member.game_skill_seconds.map { (0...600).contains($0) } ?? true)
                && member.health.valid && member.skill.valid && member.burst.valid
        }
    }

    var active: Member? {
        guard valid(at: Self.uptime), let active_slot else { return nil }
        return members[active_slot - 1]
    }

    var canRecover: Bool { active?.health.needsRecovery == true }
    var canRevive: Bool { active != nil && members.contains { $0.health.alive == false } }

    func matchesFoodCheck(_ previous: Self, revive: Bool) -> Bool {
        guard active != nil, previous.active != nil, actor == previous.actor, scene_id == previous.scene_id,
              uptime_ms >= previous.uptime_ms, members.map(\.identity) == previous.members.map(\.identity),
              gadget?.key_z == true, previous.gadget?.key_z == true, gadget?.usable != false,
              let icon = gadget?.icon, (1...96).contains(icon.utf16.count), icon == previous.gadget?.icon else { return false }
        return revive ? canRevive && previous.canRevive : canRecover && previous.canRecover
    }
}
