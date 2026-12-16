import CoreGraphics

/// 将同一套游戏世界坐标投影到大地图和左上角小地图。
enum MapMaskProjection {
    static let fullArea = CGRect(x: 0, y: 0, width: 1, height: 1)

    enum NativeView: Sendable {
        case hidden
        case big(MapScreenBounds)
        case mini(MiniViewport)

        static func validated(page: String?, map: MapScreenBounds?, mini: MiniViewport?,
                              timestamp: UInt64?, now: UInt64) -> Self {
            guard let timestamp, now >= timestamp, now - timestamp < 200 else { return .hidden }
            if page == "map", let map, mini == nil,
               [map.left, map.right, map.top, map.bottom].allSatisfy({ $0.isFinite && abs($0) <= 200_000 }),
               map.left > map.right, map.top > map.bottom { return .big(map) }
            if page == "hud", map == nil, let mini {
                let area = mini.area
                let radius = hypot(mini.halfWidth.x, mini.halfWidth.y)
                guard area.x >= 0, area.y >= 0, area.width > 0, area.height > 0,
                      area.x + area.width <= 1, area.y + area.height <= 1,
                      radius > 1, radius < 500, mini.center.x.isFinite, mini.center.y.isFinite else { return .hidden }
                return .mini(mini)
            }
            return .hidden
        }
    }

    /// 把识别在取帧缓冲区中的区域映射到实际窗口，缓冲区留边不占屏幕空间。
    static func windowArea(of area: CGRect, capturedContent: CGRect) -> CGRect {
        CGRect(x: (area.minX - capturedContent.minX) / capturedContent.width,
               y: (area.minY - capturedContent.minY) / capturedContent.height,
               width: area.width / capturedContent.width,
               height: area.height / capturedContent.height)
    }

    struct MiniViewport: Decodable, Sendable {
        struct Vector: Decodable, Sendable {
            let x: Double
            let y: Double
        }

        struct Area: Decodable, Sendable {
            let x: Double
            let y: Double
            let width: Double
            let height: Double

            func inContent(_ content: CGRect) -> CGRect {
                CGRect(x: content.minX + x * content.width, y: content.minY + y * content.height,
                       width: width * content.width, height: height * content.height)
            }
        }

        let center: Vector
        let halfWidth: Vector
        let area: Area

        /// 用识别出的向右半径求逆变换，向下半径是它旋转 90° 后的等长向量。
        func project(x: Double, y: Double) -> CGPoint? {
            let denominator = 2 * (halfWidth.x * halfWidth.x + halfWidth.y * halfWidth.y)
            guard denominator.isFinite, denominator > 0 else { return nil }
            let dx = x - center.x
            let dy = y - center.y
            return CGPoint(x: 0.5 + (dx * halfWidth.x + dy * halfWidth.y) / denominator,
                           y: 0.5 + (dy * halfWidth.x - dx * halfWidth.y) / denominator)
        }
    }

    static func location(_ projected: CGPoint?, in drawingArea: CGRect, circle: Bool) -> CGPoint? {
        guard let position = projected,
              (0...1).contains(position.x), (0...1).contains(position.y) else { return nil }
        if circle, hypot(position.x - 0.5, position.y - 0.5) > 0.5 { return nil }
        return CGPoint(x: drawingArea.minX + position.x * drawingArea.width,
                       y: drawingArea.minY + position.y * drawingArea.height)
    }
}
