import Carbon.HIToolbox
import Foundation

/// macOS 路线运行参数。槽位留空时，执行器要求先配置需要切人的动作。
struct MapRouteOptions: Codable, Equatable, Sendable {
    var partyName = ""
    var walkingSlot = 0
    var guardianSlot = 0
    var guardianIntervalSeconds = 0
    var guardianHold = false
    var gadgetIntervalSeconds = 0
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

    static let slotKeys = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4]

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
