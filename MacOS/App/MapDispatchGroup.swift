import Foundation

/// 一个可以重复运行的路线组。存储路线库的相对路径，以便重启后继续使用。
struct MapDispatchGroup: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var entries: [Entry] = []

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
