import Foundation

/// 解码 Windows AutoFightParam 中由 JavaScript 单次调用覆盖的字段。
struct MapScriptCombatParameters: Decodable {
    let combatStrategyPath: String?
    let strategy: String?
    let teamNames: String?
    let timeout: Int?
    let fightFinishDetectEnabled: Bool?
    let enableCombatTargeting: Bool?
    let pickDropsAfterFightEnabled: Bool?
    let pickDropsAfterFightSeconds: Int?
    let kazuhaPickupEnabled: Bool?
    let kazuhaPartyName: String?
    let qinDoublePickUp: Bool?
    let expBasedPickupEnabled: Bool?
    let battleThresholdForLoot: Int?
    let actionSchedulerByCd: String?
    let guardianAvatar: String?
    let guardianAvatarHold: Bool?
    let guardianCombatSkip: Bool?
    let burstEnabled: Bool?
    let checkBeforeBurst: Bool?
    let isFirstCheck: Bool?
    let rotaryFactor: Int?
    let lockLostWaitTime: Double?
    let targetingDetectionInterval: Double?
    let drawRecognitionResults: Bool?
    let swimmingEnabled: Bool?
    let onlyPickEliteDropsMode: String?
    let damageNumberRecognitionMode: String?
    let finishDetectConfig: Finish?

    struct Finish: Decodable {
        let fastCheckEnabled: Bool?
        let fastCheckParams: String?
        let checkAfterSwitchAvatar: Bool?
        let rotateFindEnemyEnabled: Bool?
        let skipFightEndCheckWhenEnemyVisible: Bool?
        let blockCheckBeforeBattleSeconds: Double?
        let paimonEndCheckEnabled: Bool?
        let paimonEndCheckDelay: Double?
        let checkEndDelay: String?
        let beforeDetectDelay: String?
    }

    var reference: String? {
        [combatStrategyPath, strategy].compactMap { $0 }.first { !$0.isEmpty }
    }

    func applying(to initial: AutoFightTask.Options) -> AutoFightTask.Options {
        var options = initial
        if let timeout { options.timeout = .seconds(min(max(timeout, 1), 3600)) }
        if let teamNames { options.teamOverride = teamNames }
        if let fightFinishDetectEnabled { options.detectFinish = fightFinishDetectEnabled }
        if let enableCombatTargeting { options.targetEnemies = enableCombatTargeting }
        if let pickDropsAfterFightEnabled { options.loot.scan = pickDropsAfterFightEnabled }
        if let pickDropsAfterFightSeconds { options.loot.scanLength = .seconds(min(max(pickDropsAfterFightSeconds, 0), 120)) }
        if let kazuhaPickupEnabled { options.loot.gather = kazuhaPickupEnabled }
        if let kazuhaPartyName { options.loot.pickupParty = kazuhaPartyName }
        if let qinDoublePickUp { options.loot.secondGather = qinDoublePickUp }
        if let expBasedPickupEnabled { options.loot.needEliteExperience = expBasedPickupEnabled }
        if let battleThresholdForLoot { options.loot.threshold = battleThresholdForLoot }
        if let actionSchedulerByCd { options.cooldownRules = actionSchedulerByCd }
        if let guardianAvatar {
            options.guardianSlot = Int(guardianAvatar).flatMap { (1...4).contains($0) ? $0 : nil }
        }
        if let guardianAvatarHold { options.guardianHold = guardianAvatarHold }
        if let guardianCombatSkip { options.guardianSkip = guardianCombatSkip }
        if let burstEnabled { options.guardianBurst = burstEnabled }
        if let checkBeforeBurst { options.finish.beforeBurst = checkBeforeBurst }
        if let isFirstCheck { options.finish.initialSearch = isFirstCheck }
        if let rotaryFactor { options.finish.rotationSpeed = min(max(rotaryFactor, 1), 13) }
        if let lockLostWaitTime, lockLostWaitTime.isFinite {
            options.targetLostDelay = .seconds(min(max(lockLostWaitTime, 0), 10))
        }
        if let targetingDetectionInterval, targetingDetectionInterval.isFinite {
            options.targetInterval = .milliseconds(min(max(targetingDetectionInterval, 30), 2000))
        }
        if let drawRecognitionResults { options.drawRecognition = drawRecognitionResults }
        if let swimmingEnabled { options.detectSwimming = swimmingEnabled }
        if let value = onlyPickEliteDropsMode.flatMap(CombatLootTask.EliteOnly.init(rawValue:)) { options.loot.eliteOnly = value }
        if let value = damageNumberRecognitionMode.flatMap(AutoFightTask.DamageMode.init(rawValue:)) { options.damageMode = value }
        if let finish = finishDetectConfig {
            options.finish.fast = finish.fastCheckEnabled ?? options.finish.fast
            options.finish.fastConditions = finish.fastCheckParams ?? options.finish.fastConditions
            options.finish.afterSwitch = finish.checkAfterSwitchAvatar ?? options.finish.afterSwitch
            options.finish.turnToFindEnemy = finish.rotateFindEnemyEnabled ?? options.finish.turnToFindEnemy
            options.finish.skipWhileEnemyVisible = !options.finish.turnToFindEnemy
                && (finish.skipFightEndCheckWhenEnemyVisible ?? options.finish.skipWhileEnemyVisible)
            options.finish.paimonCheck = finish.paimonEndCheckEnabled ?? options.finish.paimonCheck
            options.finish.checkDelay = finish.checkEndDelay ?? options.finish.checkDelay
            options.finish.probeDelay = finish.beforeDetectDelay ?? options.finish.probeDelay
            if let delay = finish.paimonEndCheckDelay, delay.isFinite {
                options.finish.paimonDelay = .seconds(min(max(delay, 0.05), 0.4))
            }
            if let delay = finish.blockCheckBeforeBattleSeconds, delay.isFinite {
                options.finish.blockAtStart = .seconds(min(max(delay, 0), 10))
            }
        }
        return options
    }

    struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue _: Int) { return nil }
    }
}
