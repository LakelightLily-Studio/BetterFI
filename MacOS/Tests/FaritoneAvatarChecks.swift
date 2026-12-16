import Foundation

@main
enum FaritoneAvatarChecks {
    @MainActor static func main() async throws {
        let json = #"""
        {"version":2,"seq":1,"uptime_ms":500,"ttl_ms":250,"ready":true,"actor":"Lisa","active_slot":1,
         "scope":"visible_hud","active_slot_source":"matched_object_tag","gadget":{"key_z":null,"icon":null},
         "scene_id":42,"members":[{"slot":1,"identity":"Lisa","name":"丽莎",
         "health":{"source":"hud","current":15,"maximum":100,"ratio":0.15,"alive":true,"low":null},
         "skill":{"source":"hud","seconds":4.5},"burst":{"source":"unavailable",
         "cooldown":{"source":"unavailable"}}}],"events":[{"kind":"party","slot":0}]}
        """#
        func decode(_ text: String) throws -> FaritoneAvatar {
            try JSONDecoder().decode(FaritoneAvatar.self, from: Data(text.utf8))
        }
        let sample = try decode(json)
        precondition(sample.members[0].game_skill_seconds == nil)
        for seconds in [-1, 0, 15, 600, 601] {
            let updated = try decode(json.replacingOccurrences(of: "\"skill\":", with: "\"game_skill_seconds\":\(seconds),\"skill\":"))
            precondition(updated.valid(at: 500) == (0...600).contains(seconds))
        }
        precondition(sample.valid(at: 750) && !sample.valid(at: 499) && !sample.valid(at: 751))
        precondition(sample.members[0].health.needsRecovery && sample.members[0].burst.ready == nil && sample.gadget?.key_z == nil)
        for (before, after) in [("\"version\":2", "\"version\":1"), ("0.15", "0.6"), ("\"slot\":1", "\"slot\":2"),
                                ("visible_hud", "unknown"), ("4.5", "-1"), ("\"low\":null", "\"low\":false")] {
            let invalid = try decode(json.replacingOccurrences(of: before, with: after))
            precondition(!invalid.valid(at: 500))
        }
        try await AutoEatChecks.run(resources: URL(filePath: CommandLine.arguments[1]))
        print("角色状态、来源、过期与营养袋复查通过")
    }
}
