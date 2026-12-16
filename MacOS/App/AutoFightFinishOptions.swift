import Foundation

/// 对应 Windows 的脱战探测时机、延时和寻敌选项。
struct AutoFightFinishOptions: Sendable {
    var fast = false
    var fastConditions = ""
    var afterSwitch = false
    var turnToFindEnemy = false
    var skipWhileEnemyVisible = false
    var blockAtStart: Duration = .zero
    var paimonCheck = false
    var paimonDelay: Duration = .milliseconds(200)
    var checkDelay = "0.4;钟离,1.4;"
    var probeDelay = "0.4"
    var rotationSpeed = 12
    var beforeBurst = false
    var initialSearch = false

    var probe: Duration { .seconds(Self.number(probeDelay, in: 0.05...1.5) ?? 0.45) }

    func delay(after avatar: String?) -> Duration {
        var general: Double = 1.5
        var specific: Double?
        for component in Self.fields(checkDelay) {
            let parts = component.split(whereSeparator: { $0 == "," || $0 == "，" }).map(Self.clean)
            if parts.count == 1, let value = Self.number(parts[0], in: 0...10) { general = value }
            if parts.count == 2, avatar != nil, Self.name(parts[0]) == avatar, let value = Self.number(parts[1], in: 0...10) {
                specific = value
            }
        }
        return .seconds(specific ?? general)
    }

    func shouldCheck(since last: Duration, after avatar: String?) -> Bool {
        guard fast else { return false }
        var interval = 5.0
        var byName = false
        for item in Self.fields(fastConditions) {
            if let value = Self.number(item, in: 0...120) {
                interval = value
            } else if let avatar, Self.name(item) == avatar {
                byName = true
            }
        }
        return byName || (interval > 0 && last > .seconds(interval))
    }

    static func fields(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == ";" || $0 == "；" }).map(clean)
    }

    static func clean(_ text: Substring) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func name(_ value: String) -> String {
        CombatStrategyLibrary.avatar(named: value)?.name ?? value
    }

    static func number(_ value: String, in range: ClosedRange<Double>) -> Double? {
        guard let parsed = Double(value.trimmingCharacters(in: .whitespacesAndNewlines)),
              parsed.isFinite, range.contains(parsed) else { return nil }
        return parsed
    }
}
