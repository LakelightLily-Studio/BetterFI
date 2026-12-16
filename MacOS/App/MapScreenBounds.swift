import CoreGraphics

/// 截图四边对应的游戏坐标，原版游戏坐标轴与屏幕坐标轴相反。
struct MapScreenBounds: Decodable, Sendable {
    let left: Double
    let right: Double
    let top: Double
    let bottom: Double

    func project(x: Double, y: Double) -> CGPoint? {
        guard left.isFinite, right.isFinite, top.isFinite, bottom.isFinite, left > right, top > bottom else { return nil }
        return CGPoint(x: (left - x) / (left - right), y: (top - y) / (top - bottom))
    }

    func position(at point: CGPoint) -> CGPoint {
        CGPoint(x: left - (left - right) * point.x, y: top - (top - bottom) * point.y)
    }
}
