import Foundation
import Observation

/// 将原版自动战斗配置绑定到 macOS 持久化设置。
@MainActor
@Observable
final class AutoFightSettings {
    private static let prefix = "AutoFight."
    var strategy = UserDefaults.standard.string(forKey: prefix + "Strategy") ?? CombatStrategyLibrary.automatic {
        didSet { Self.save(strategy, "Strategy") }
    }
    var teamNames = UserDefaults.standard.string(forKey: prefix + "TeamNames") ?? "" {
        didSet { Self.save(teamNames, "TeamNames") }
    }
    var detectFinish = UserDefaults.standard.object(forKey: prefix + "DetectFinish") as? Bool ?? true {
        didSet { Self.save(detectFinish, "DetectFinish") }
    }

    private(set) var advanced = AutoFightConfiguration.Advanced(
        timeout: UserDefaults.standard.object(forKey: prefix + "Timeout") as? Int ?? 120,
        targetEnemies: UserDefaults.standard.bool(forKey: prefix + "TargetEnemies"),
        toggles: UserDefaults.standard.dictionary(forKey: prefix + "Toggles") as? [String: Bool] ?? [:],
        fields: UserDefaults.standard.dictionary(forKey: prefix + "Fields") as? [String: String] ?? [:],
        numbers: UserDefaults.standard.dictionary(forKey: prefix + "Numbers") as? [String: Double] ?? [:]
    ) {
        didSet {
            if advanced.timeout != oldValue.timeout { Self.save(advanced.timeout, "Timeout") }
            if advanced.targetEnemies != oldValue.targetEnemies { Self.save(advanced.targetEnemies, "TargetEnemies") }
            if advanced.toggles != oldValue.toggles { Self.save(advanced.toggles, "Toggles") }
            if advanced.fields != oldValue.fields { Self.save(advanced.fields, "Fields") }
            if advanced.numbers != oldValue.numbers { Self.save(advanced.numbers, "Numbers") }
        }
    }

    var timeout: Int {
        get { advanced.timeout }
        set { advanced.timeout = newValue }
    }

    var targetEnemies: Bool {
        get { advanced.targetEnemies }
        set { advanced.targetEnemies = newValue }
    }

    subscript(_ key: AutoFightConfiguration.Toggle) -> Bool {
        get { advanced[key] }
        set { advanced[key] = newValue }
    }

    subscript(_ key: AutoFightConfiguration.Text) -> String {
        get { advanced[key] }
        set { advanced[key] = newValue }
    }

    subscript(_ key: AutoFightConfiguration.Number) -> Double {
        get { advanced[key] }
        set { advanced[key] = newValue }
    }

    var options: AutoFightTask.Options { options(for: nil) }

    func options(for group: MapDispatchGroup.Combat?) -> AutoFightTask.Options {
        let values = group?.advanced ?? advanced
        let finish = AutoFightFinishOptions(
            fast: values[.fastCheck], fastConditions: values[.fastCheck], afterSwitch: values[.checkAfterSwitch],
            turnToFindEnemy: values[.rotateSearch], skipWhileEnemyVisible: values[.skipWhileVisible],
            blockAtStart: .seconds(values[.initialBlock]), paimonCheck: values[.paimonCheck],
            paimonDelay: .seconds(values[.paimonDelay]), checkDelay: values[.checkDelay], probeDelay: values[.probeDelay],
            rotationSpeed: Int(values[.speed]), beforeBurst: values[.checkBeforeBurst], initialSearch: values[.initialSearch])
        return .init(timeout: .seconds(min(max(values.timeout, 1), 3600)),
                     detectFinish: group?.detectFinish ?? detectFinish, targetEnemies: values.targetEnemies,
                     teamOverride: group?.teamNames ?? teamNames,
                     finish: finish, targetInterval: .milliseconds(values[.targetingInterval]),
                     targetLostDelay: .seconds(values[.lostDelay]), cooldownRules: values[.cooldownRules],
                     guardianSlot: Int(values[.guardian]).flatMap { (1...4).contains($0) ? $0 : nil },
                     guardianHold: values[.guardianHold], guardianSkip: values[.guardianSkip], guardianBurst: values[.guardianBurst],
                     detectSwimming: values[.detectSwimming], loot: .init(
                        scan: group?.pickup ?? values[.pickup], scanLength: .seconds(values[.pickupLength]), gather: values[.gather],
                        secondGather: values[.doubleGather], needEliteExperience: values[.eliteExperience],
                        pickupParty: values[.pickupParty], threshold: Int(values[.pickupThreshold]),
                        eliteOnly: CombatLootTask.EliteOnly(rawValue: values[.eliteDrops]) ?? .closed),
                     damageMode: AutoFightTask.DamageMode(rawValue: values[.damageMode]) ?? .color,
                     drawRecognition: values[.drawRecognition])
    }

    private static func save(_ value: Any, _ key: String) {
        UserDefaults.standard.set(value, forKey: prefix + key)
    }
}
