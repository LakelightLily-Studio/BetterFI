import CoreGraphics

/// 专辑右下角的演奏入口。图标和文字都必须出现在对应的按钮区域内。
enum MusicAlbumEntry {
    private static let textRegion = CGRect(x: 0.70, y: 0, width: 0.30, height: 0.23)

    /// 通用确认图标也可能出现在其他按钮上，只有专辑右侧底部的命中可直接使用。
    static func acceptTemplate(_ point: MapScreenPoint?) -> MapScreenPoint? {
        guard let point, (0.77..<0.98).contains(point.x), (0.79..<0.99).contains(point.y) else { return nil }
        return point
    }

    /// 图标因样式或缩放未匹配时，可用实际按钮文字定位点击点。
    static func findText(in image: CGImage, using reader: MapTextReader) async throws -> MapScreenPoint? {
        try await reader.find(["前往演奏", "Go to Performance", "Proceed to Performance"], in: image, region: textRegion)
    }
}
