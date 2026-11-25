import CoreGraphics

/// 专辑进入演奏所用的三个控件，按当前窗口中的标签确定点击位置。
enum MusicAlbumEntry {
    private static let entryRegion = CGRect(x: 0.70, y: 0, width: 0.30, height: 0.23)
    private static let difficultyRegion = CGRect(x: 0.11, y: 0.39, width: 0.78, height: 0.40)
    private static let startRegion = CGRect(x: 0.20, y: 0, width: 0.67, height: 0.22)

    /// 专辑右下角的演奏入口。
    static func findText(in image: CGImage, using reader: MapTextReader) async throws -> MapScreenPoint? {
        try await reader.find(["前往演奏", "Go to Performance", "Proceed to Performance"], in: image,
                              region: entryRegion, exact: true)
    }

    /// 难度卡片上的文字中心也在卡片的可点击范围内。
    static func findDifficulty(_ difficulty: MusicAlbumSettings.Difficulty, in image: CGImage,
                               using reader: MapTextReader) async throws -> MapScreenPoint? {
        let names: [String] = switch difficulty {
        case .normal: ["普通", "Normal"]
        case .hard: ["困难", "困難", "Hard"]
        case .master: ["大师", "大師", "Master", "Expert", "Pro"]
        case .legendary: ["传说", "傳說", "Legendary"]
        case .all: []
        }
        guard !names.isEmpty else { return nil }
        return try await reader.find(names, in: image, region: difficultyRegion, exact: true)
    }

    /// 难度页底部的开始按钮，与其他共用确认图标的功能分开定位。
    static func findStart(in image: CGImage, using reader: MapTextReader) async throws -> MapScreenPoint? {
        try await reader.find(["开始演奏", "開始演奏", "Start Performance", "Begin Performance"], in: image,
                              region: startRegion, exact: true)
    }
}
