import CoreGraphics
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
        bearing(toX: point.x, y: point.y)
    }

    func distance(to position: MapPlayerPosition) -> Double {
        hypot(position.x - x, position.y - y)
    }

    func bearing(toX targetX: Double, y targetY: Double) -> Double {
        atan2(y - targetY, x - targetX) * 180 / .pi
    }
}

/// 只接受相互一致的观测，校正当前路径段的定位与镜头读数。
struct MapRouteCalibration {
    var offset = CGPoint.zero
    var headingOffset = 0.0
    var cameraDegreesPerPixel: Double?

    func apply(to position: MapPlayerPosition) -> MapPlayerPosition {
        MapPlayerPosition(x: position.x + offset.x, y: position.y + offset.y,
                          heading: Self.angleDifference(position.heading + headingOffset, 0),
                          confidence: position.confidence)
    }

    static func stablePosition(_ positions: [MapPlayerPosition]) -> MapPlayerPosition? {
        guard positions.count >= 3, let last = positions.last,
              positions.allSatisfy({ $0.distance(to: last) <= 2.5 }) else { return nil }
        return MapPlayerPosition(x: positions.map(\.x).reduce(0, +) / Double(positions.count),
                                 y: positions.map(\.y).reduce(0, +) / Double(positions.count),
                                 heading: last.heading, confidence: last.confidence)
    }

    static func anchorOffset(from position: MapPlayerPosition, to anchor: CGPoint, uncertainty: Double = 2.5) -> CGPoint? {
        let result = CGPoint(x: anchor.x - position.x, y: anchor.y - position.y)
        let distance = hypot(result.x, result.y)
        guard distance <= 24 else { return nil }
        return distance >= uncertainty ? result : .zero
    }

    static func angleDifference(_ target: Double, _ current: Double) -> Double {
        let delta = (target - current).truncatingRemainder(dividingBy: 360)
        if delta < -180 { return delta + 360 }
        if delta > 180 { return delta - 360 }
        return delta
    }

    static func cameraGain(_ right: Double, _ left: Double, pixels: Int) -> Double? {
        let gain = (right - left) / (2 * Double(pixels))
        guard right * left < 0, abs(right + left) <= 6, (0.04...1.2).contains(abs(gain)) else { return nil }
        return gain
    }

    static func headingCorrection(_ first: Double, _ second: Double) -> Double? {
        let difference = angleDifference(second, first)
        guard abs(first) <= 35, abs(second) <= 35, abs(difference) <= 8 else { return nil }
        let correction = first + difference / 2
        return abs(correction) >= 3 ? correction : 0
    }

    static func sprintAccelerated(walkSpeed: Double, sprintSpeed: Double) -> Bool {
        walkSpeed > 0 && sprintSpeed >= walkSpeed * 1.18 && sprintSpeed - walkSpeed >= 0.8
    }
}

/// 为路线移动决定何时边走边转，以及缺少新定位反馈时最多保持多久。
struct MapRouteSteering {
    let mode: String
    let distance: Double

    var turnsWhileAdvancing: Bool { ["fly", "run", "walk", "dash"].contains(mode) }

    /// 容许完整转向，并把连续鼠标修正限制在可由下一帧重新评估的幅度。
    func movingTurnDelta(for angle: Double, cameraGain: Double? = nil,
                         whileUsingTelemetry: Bool = false, precise: Bool = false) -> Int {
        guard turnsWhileAdvancing || whileUsingTelemetry, abs(angle) > (precise ? 5 : 8) else { return 0 }
        let gain = cameraGain.map { 0.72 / $0 } ?? (abs(angle) > 45 ? 2.4 : 1.35)
        return Int(min(250, max(-250, (angle * gain).rounded())))
    }

    var forwardTimeout: Duration {
        if !turnsWhileAdvancing { return .milliseconds(380) }
        if mode == "fly" || distance > 10 { return .milliseconds(600) }
        return .milliseconds(Int(min(380, max(200, (distance - 4) * 60))))
    }
}
