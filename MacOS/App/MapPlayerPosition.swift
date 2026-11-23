import Foundation

/// 原版路线坐标和以图像右方为零度的镜头朝向。
struct MapPlayerPosition: Decodable, Sendable {
    let x: Double
    let y: Double
    let heading: Double
    let confidence: Double

    func distance(to point: MapRoutePoint) -> Double {
        hypot(x - point.x, y - point.y)
    }

    func bearing(to point: MapRoutePoint) -> Double {
        atan2(y - point.y, x - point.x) * 180 / .pi
    }
}
