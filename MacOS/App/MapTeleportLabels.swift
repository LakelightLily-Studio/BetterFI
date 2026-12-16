import CoreGraphics
import Foundation

/// 地图控件的文字搜索范围和归一化点击位置。
enum MapTeleportLabels {
    static let selector = CGRect(x: 0.65, y: 0.86, width: 0.35, height: 0.14)
    static let menu = CGRect(x: 0.62, y: 0.025, width: 0.38, height: 0.94)
    static let candidates = CGRect(x: 0.59, y: 0.12, width: 0.40, height: 0.72)
    static let confirmation = CGRect(x: 0.65, y: 0.81, width: 0.35, height: 0.19)
    // PlayCover 小窗口的标准按钮文字与图标、F 键提示分开识别。
    static let confirmationText = CGRect(x: 0.82, y: 0.917, width: 0.13, height: 0.061)

    static let teleport = ["传送", "傳送", "Teleport", "F 传送", "F 傳送", "F传送", "F傳送", "F Teleport"]

    static func confirmation(near icon: MapScreenPoint) -> CGRect {
        CGRect(x: icon.x - 0.018, y: icon.y - 0.038, width: 0.26, height: 0.076)
            .intersection(confirmation)
    }

    static func confirmationPoint(in frame: CGImage, icon: MapScreenPoint?, reader: MapTextReader) async throws -> CGPoint? {
        if let icon {
            let nearby = try await reader.labels(teleport, in: frame, region: confirmation(near: icon), match: .word)
            if let label = best(nearby) { return label.location }
        }
        let text = try await reader.labels(teleport, in: frame, region: confirmationText, match: .word)
        if let label = best(text) { return label.location }
        let labels = try await reader.labels(teleport, in: frame, region: confirmation, match: .word)
        if let label = best(labels) { return label.location }
        // GoTeleport 模板匹配的是确认按钮内部的图标。仅在已选中目标后使用。
        return icon.flatMap { confirmation.contains($0.location) ? $0.location : nil }
    }

    private static let translations = [
        "提瓦特": "Teyvat", "蒙德": "Mondstadt", "璃月": "Liyue", "稻妻": "Inazuma", "须弥": "Sumeru",
        "枫丹": "Fontaine", "纳塔": "Natlan", "挪德卡莱": "Nod-Krai", "至冬": "Snezhnaya", "尘歌壶": "Serenitea Pot",
        "渊下宫": "Enkanomiya", "层岩巨渊": "The Chasm", "旧日之海": "Sea of Bygone Eras"
    ]

    static func aliases(for names: [String]) -> [String] {
        var seen: Set<String> = []
        return names.flatMap { name in
            [name, name.applyingTransform(.init("Simplified-Traditional"), reverse: false), translations[name]].compactMap { $0 }
        }.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// 区域列表包含上下排列的地区名称，用这个布局排除底图上的单个地名。
    static func hasAreaMenu(_ labels: [MapTextReader.Label]) -> Bool {
        let rows = labels.filter { !selector.contains($0.location) }
        return rows.contains { first in
            rows.contains { next in
                first.name != next.name && abs(first.location.x - next.location.x) <= 0.13 &&
                    abs(first.location.y - next.location.y) >= 0.035
            }
        }
    }

    static func best(_ labels: [MapTextReader.Label]) -> MapTextReader.Label? {
        labels.max { lhs, rhs in
            if lhs.exact != rhs.exact { return rhs.exact }
            return lhs.confidence < rhs.confidence
        }
    }
}
