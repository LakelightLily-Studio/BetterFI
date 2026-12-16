import Foundation

/// 一个可以重复运行的路线组。存储路线库的相对路径，以便重启后继续使用。
struct MapDispatchGroup: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var entries: [Entry] = []
    var combat: Combat?

    /// 配置组选用自己的战斗设置。旧组缺少高级配置时继承对应的全局值。
    struct Combat: Codable, Equatable, Sendable {
        var strategy: String
        var teamNames: String
        var detectFinish: Bool
        var pickup: Bool
        var advanced: AutoFightConfiguration.Advanced?
    }

    struct Entry: Codable, Equatable, Identifiable, Sendable {
        var id = UUID()
        var file: String
        var kind: Kind = .route
        var enabled = true
        var repeats = 1
    }

    enum Kind: String, Codable, Sendable {
        case route
        case script
    }
}
