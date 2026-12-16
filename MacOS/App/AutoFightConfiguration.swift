import Foundation

/// 原版「Config.AutoFightConfig」卡片中的字段及本机默认值。
enum AutoFightConfiguration {
    private static let prefix = "Config.AutoFightConfig."

    /// 全局设置与配置组共用的战斗字段和有效值规则。
    struct Advanced: Codable, Equatable, Sendable {
        var timeout: Int
        var targetEnemies: Bool
        var toggles: [String: Bool]
        var fields: [String: String]
        var numbers: [String: Double]

        subscript(_ key: Toggle) -> Bool {
            get { toggles[key.rawValue] ?? key.initial }
            set {
                toggles[key.rawValue] = newValue
                if newValue && key == .rotateSearch { toggles[Toggle.skipWhileVisible.rawValue] = false }
                if newValue && key == .skipWhileVisible { toggles[Toggle.rotateSearch.rawValue] = false }
            }
        }

        subscript(_ key: Text) -> String {
            get { fields[key.rawValue] ?? key.initial }
            set { fields[key.rawValue] = newValue }
        }

        subscript(_ key: Number) -> Double {
            get {
                let details = key.details
                guard let value = numbers[key.rawValue], value.isFinite else { return details.initial }
                return min(max(value, details.range.lowerBound), details.range.upperBound)
            }
            set {
                guard newValue.isFinite else { return }
                let range = key.details.range
                numbers[key.rawValue] = min(max(newValue, range.lowerBound), range.upperBound)
            }
        }
    }

    enum Toggle: String {
        case fastCheck = "FinishDetectConfig.FastCheckEnabled"
        case checkAfterSwitch = "FinishDetectConfig.CheckAfterSwitchAvatar"
        case rotateSearch = "FinishDetectConfig.RotateFindEnemyEnabled"
        case skipWhileVisible = "FinishDetectConfig.SkipFightEndCheckWhenEnemyVisible"
        case paimonCheck = "FinishDetectConfig.PaimonEndCheckEnabled"
        case checkBeforeBurst = "FinishDetectConfig.CheckBeforeBurst"
        case initialSearch = "FinishDetectConfig.IsFirstCheck"
        case guardianHold = "GuardianAvatarHold"
        case guardianSkip = "GuardianCombatSkip"
        case guardianBurst = "BurstEnabled"
        case detectSwimming = "SwimmingEnabled"
        case pickup = "PickDropsAfterFightEnabled"
        case gather = "KazuhaPickupEnabled"
        case doubleGather = "QinDoublePickUp"
        case eliteExperience = "ExpBasedPickupEnabled"
        case drawRecognition = "DrawRecognitionResults"

        init?(binding: String?) {
            guard let property = AutoFightConfiguration.property(binding) else { return nil }
            self.init(rawValue: property)
        }

        var initial: Bool {
            switch self {
            case .detectSwimming, .pickup, .gather, .drawRecognition: true
            default: false
            }
        }

    }

    enum Text: String {
        case fastCheck = "FinishDetectConfig.FastCheckParams"
        case checkDelay = "FinishDetectConfig.CheckEndDelay"
        case probeDelay = "FinishDetectConfig.BeforeDetectDelay"
        case cooldownRules = "ActionSchedulerByCd"
        case guardian = "GuardianAvatar"
        case pickupParty = "KazuhaPartyName"
        case damageMode = "DamageNumberRecognitionMode"
        case eliteDrops = "OnlyPickEliteDropsMode"

        init?(binding: String?) {
            guard let property = AutoFightConfiguration.property(binding) else { return nil }
            self.init(rawValue: property)
        }

        var initial: String {
            switch self {
            case .checkDelay: "0.4;钟离,1.4;"
            case .probeDelay: "0.4"
            case .damageMode: "Color"
            case .eliteDrops: "Closed"
            default: ""
            }
        }

    }

    enum Number: String {
        case initialBlock = "FinishDetectConfig.BlockCheckBeforeBattleSeconds"
        case paimonDelay = "FinishDetectConfig.PaimonEndCheckDelay"
        case speed = "FinishDetectConfig.RotaryFactor"
        case lostDelay = "LockLostWaitTime"
        case targetingInterval = "TargetingDetectionInterval"
        case pickupLength = "PickDropsAfterFightSeconds"
        case pickupThreshold = "BattleThresholdForLoot"

        init?(binding: String?) {
            guard let property = AutoFightConfiguration.property(binding) else { return nil }
            self.init(rawValue: property)
        }

        var details: (title: String, initial: Double, range: ClosedRange<Double>) {
            switch self {
            case .initialBlock: ("开战后暂停结束检测（秒）", 0, 0...10)
            case .paimonDelay: ("派蒙检测延时（秒）", 0.2, 0.05...0.4)
            case .speed: ("旋转速度", 12, 1...13)
            case .lostDelay: ("脱锁等待（秒）", 0.5, 0...10)
            case .targetingInterval: ("索敌检测间隔（毫秒）", 50, 30...2000)
            case .pickupLength: ("掉落物扫描时长（秒）", 15, 0...120)
            case .pickupThreshold: ("最低战斗人次", 0, 0...1000)
            }
        }

    }

    private static func property(_ binding: String?) -> String? {
        guard let binding, binding.hasPrefix(prefix) else { return nil }
        return String(binding.dropFirst(prefix.count))
    }
}
