import Foundation
import Observation

/// 持久化专辑的目标难度和已完成乐曲的跳过条件。
@MainActor
@Observable
final class MusicAlbumSettings {
    enum Difficulty: String, CaseIterable, Sendable {
        case legendary = "传说"
        case master = "大师"
        case hard = "困难"
        case normal = "普通"
        case all = "所有"

        var tracks: [Difficulty] { self == .all ? [.normal, .hard, .master, .legendary] : [self] }

        /// 与识别器返回的四档成绩顺序一致。
        var scoreIndex: Int? {
            switch self {
            case .normal: 0
            case .hard: 1
            case .master: 2
            case .legendary: 3
            case .all: nil
            }
        }
    }

    private static let difficultyKey = "MusicAlbumDifficulty"
    private static let canorusKey = "MusicAlbumMustCanorus"

    var difficulty = UserDefaults.standard.string(forKey: difficultyKey)
        .flatMap(Difficulty.init(rawValue:)) ?? .legendary {
        didSet { UserDefaults.standard.set(difficulty.rawValue, forKey: Self.difficultyKey) }
    }

    var mustCanorus = UserDefaults.standard.bool(forKey: canorusKey) {
        didSet { UserDefaults.standard.set(mustCanorus, forKey: Self.canorusKey) }
    }
}
