import CoreGraphics

/// 将同一套游戏世界坐标投影到大地图和左上角小地图。
enum MapMaskProjection {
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
        if circle, hypot(position.x - 0.5, position.y - 0.5) > 0.47 { return nil }
        return CGPoint(x: drawingArea.minX + position.x * drawingArea.width,
                       y: drawingArea.minY + position.y * drawingArea.height)
    }
}
