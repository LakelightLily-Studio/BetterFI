import Foundation

/// 原版内置传送点，用于将录制坐标吸附到游戏中的实际地图标记。
struct MapTeleportCatalog: Decodable {
    struct Scene: Decodable {
        let mapName: String
        let description: String
        let points: [Destination]
    }

    struct Destination: Decodable, Sendable {
        /// 游戏地图标记 ID。老目录仅有坐标时仍可供原版识图使用。
        var id: UInt32? = nil
        let name: String
        let country: String
        let type: String
        let position: [Double]
        let tranPosition: [Double]?

        var x: Double { position[2] }
        var y: Double { position[0] }

        var landing: (x: Double, y: Double, altitude: Double)? {
            guard type == "Goddess" || type == "TeleportWaypoint", let tranPosition,
                  tranPosition.count == 3, tranPosition.allSatisfy(\.isFinite),
                  tranPosition[2] != 0 || tranPosition[0] != 0 else { return nil }
            return (tranPosition[2], tranPosition[0], tranPosition[1])
        }

        func matchesLanding(_ player: MapPlayerPosition, altitude: Double?) -> Bool {
            guard let landing, let altitude else { return false }
            return hypot(player.x - landing.x, player.y - landing.y) <= 2 && abs(altitude - landing.altitude) <= 2
        }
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

    func waypointCorrections(for points: [MapMaskAPI.Point]) -> [Int: Destination] {
        let web = points.filter { $0.labelId == MapMaskAPI.Point.waypointLabelID }
        guard !web.isEmpty, let scene = data.first(where: { $0.mapName == MapRouteScene.teyvat.rawValue }) else { return [:] }
        let native = scene.points.filter { $0.type == "TeleportWaypoint" && $0.position.count >= 3 && $0.x.isFinite && $0.y.isFinite }
        var result: [Int: Destination] = [:]
        for point in web {
            guard let match = Self.uniqueNearby(in: native, distance: { hypot($0.x - point.x, $0.y - point.y) }),
                  let reverse = Self.uniqueNearby(in: web, distance: { hypot($0.x - match.x, $0.y - match.y) }),
                  reverse.id == point.id else { continue }
            result[point.id] = match
        }
        return result
    }

    /// 校准只接受 32 米内的双向最近点，离第二候选不足 12 米时保留原坐标。
    private static func uniqueNearby<T>(in candidates: [T], distance: (T) -> Double) -> T? {
        var closest: T?
        var best = Double.infinity
        var second = Double.infinity
        for candidate in candidates {
            let gap = distance(candidate)
            if gap < best {
                second = best
                best = gap
                closest = candidate
            } else {
                second = min(second, gap)
            }
        }
        return best <= 32 && second - best >= 12 ? closest : nil
    }
}
