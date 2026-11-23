import Foundation

/// 原版内置传送点，用于将录制坐标吸附到游戏中的实际地图标记。
struct MapTeleportCatalog: Decodable {
    struct Scene: Decodable {
        let mapName: String
        let description: String
        let points: [Destination]
    }

    struct Destination: Decodable {
        let name: String
        let country: String
        let type: String
        let position: [Double]
        let tranPosition: [Double]?

        var x: Double { position[2] }
        var y: Double { position[0] }
    }

    let data: [Scene]

    static func load() throws -> Self {
        guard let url = Bundle.main.url(forResource: "TeleportPoints", withExtension: "json") else {
            throw MapRouteError("找不到传送点数据。")
        }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }

    func nearest(to point: MapRoutePoint, on scene: MapRouteScene, type: String? = nil) -> (Scene, Destination)? {
        guard let sceneData = data.first(where: { $0.mapName == scene.rawValue }),
              let closest = sceneData.points.filter({ $0.position.count >= 3 && (type == nil || $0.type == type) }).min(by: {
                  hypot($0.x - point.x, $0.y - point.y) < hypot($1.x - point.x, $1.y - point.y)
              }) else { return nil }
        return (sceneData, closest)
    }
}
