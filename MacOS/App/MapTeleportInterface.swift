import CoreGraphics

/// 大地图和传送面板上识别到的控件。
struct MapTeleportInterface: Decodable, Sendable {
    let mapControl: MapScreenPoint?
    let close: MapScreenPoint?
    let teleport: MapScreenPoint?
    let choose: MapScreenPoint?
    let waypoint: MapScreenPoint?
    let ground: MapScreenPoint?
    let areaSelector: MapScreenPoint?

    var isMapOpen: Bool { mapControl != nil }
}

/// 识别器返回的控件中心采用归一化窗口坐标。
struct MapScreenPoint: Decodable, Sendable {
    let x: Double
    let y: Double

    var location: CGPoint { CGPoint(x: x, y: y) }
}
