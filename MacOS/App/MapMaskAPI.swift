import Foundation

/// 读取原版使用的公开互动地图接口，点位转换为路线定位器的坐标。
actor MapMaskAPI {
    enum Source: String, CaseIterable, Identifiable, Sendable {
        case miyoushe = "米游社大地图"
        case hoyolab = "HoYoLAB"

        var id: String { rawValue }
        var host: String { self == .miyoushe ? "waf-api-takumi.mihoyo.com" : "sg-public-api-static.hoyolab.com" }
        var referer: String { self == .miyoushe ? "https://act.mihoyo.com/" : "https://act.hoyolab.com/" }
    }

    enum Language: String, CaseIterable, Identifiable, Sendable {
        case english = "en-us"
        case portuguese = "pt-pt"
        case spanish = "es-es"

        var id: String { rawValue }
        var title: String {
            switch self {
            case .english: "English"
            case .portuguese: "Português"
            case .spanish: "Español"
            }
        }
    }

    struct Dataset: Hashable, Sendable {
        let source: Source
        let language: Language

        var languageCode: String { source == .miyoushe ? "zh-cn" : language.rawValue }
        var storageKey: String { source.id + "." + languageCode }
    }

    struct Label: Decodable, Identifiable, Sendable {
        let id: Int
        let name: String
        let icon: String?
        let children: [Label]?
        let sort: Int?
        let displayPriority: Int?
        let pointCount: Int?
        var iconURL: URL? { MapMaskAPI.httpsURL(icon) }

        var orderedChildren: [Label] {
            guard let children, !children.isEmpty else { return [self] }
            return Self.ordered(children)
        }

        static func ordered(_ labels: [Label]) -> [Label] {
            labels.sorted { ($0.sort ?? 0, $0.displayPriority ?? 0, $0.id) < ($1.sort ?? 0, $1.displayPriority ?? 0, $1.id) }
        }
    }

    struct Point: Decodable, Identifiable, Sendable {
        // 米游社和 HoYoLAB 共用传送锚点分类编号。
        static let waypointLabelID = 3

        let id: Int
        let labelId: Int
        let xPos: Double
        let yPos: Double

        var x: Double { -749.75 - xPos }
        var y: Double { 2322 - yPos }

        /// 米游社和 HoYoLAB 的急冻树洞口电气水晶使用了同一个偏移标注。
        func correctingKnownPosition() -> Point {
            guard id == 2923, labelId == 63, abs(xPos - 915.5) < 0.01,
                  abs(yPos - 250.14384) < 0.01 else { return self }
            // 在水晶正上方的小地图回放定位约为 (-1643.5, 2075.6)。
            // 只替换两站当前共有的原始坐标，上游更新后直接使用新标注。
            return Point(id: id, labelId: labelId, xPos: 893.75, yPos: 246.4)
        }
    }

    struct Detail: Decodable, Sendable {
        struct Link: Decodable, Sendable {
            let text: String?
            let url: String?
            var destination: URL? { MapMaskAPI.httpsURL(url) }
        }

        let content: String?
        let img: String?
        let urlList: [Link]?
        var imageURL: URL? { MapMaskAPI.httpsURL(img) }
    }

    private struct Envelope<Value: Decodable>: Decodable {
        let retcode: Int
        let message: String
        let data: Value?
    }

    private struct Tree: Decodable { let tree: [Label] }
    private struct Points: Decodable { let pointList: [Point] }
    private struct Info: Decodable { let info: Detail }
    private struct PointKey: Hashable {
        let dataset: Dataset
        let parent: Int
    }

    private var trees: [Dataset: [Label]] = [:]
    private var points: [PointKey: [Point]] = [:]
    private lazy var teleportCatalog = try? MapTeleportCatalog.load()

    /// 网站锚点允许手工标注。仅用可唯一配对的游戏内置锚点修正绘制位置。
    func waypointCorrections(for points: [Point]) -> [Int: MapTeleportCatalog.Destination] {
        teleportCatalog?.waypointCorrections(for: points) ?? [:]
    }

    func labels(for dataset: Dataset) async throws -> [Label] {
        if let cached = trees[dataset] { return cached }
        let tree = try await fetch(Tree.self, dataset: dataset, path: "v2/map/label/tree")
        let ordered = Label.ordered(tree.tree)
        trees[dataset] = ordered
        return ordered
    }

    func points(for dataset: Dataset, parent: Int) async throws -> [Point] {
        let key = PointKey(dataset: dataset, parent: parent)
        if let cached = points[key] { return cached }
        let result = try await fetch(Points.self, dataset: dataset, path: "v3/map/point/list",
                                     query: [.init(name: "label_ids", value: String(parent))])
        let valid = result.pointList.filter { $0.x.isFinite && $0.y.isFinite }.map { $0.correctingKnownPosition() }
        points[key] = valid
        return valid
    }

    func detail(for dataset: Dataset, point: Int) async throws -> Detail {
        let result = try await fetch(Info.self, dataset: dataset, path: "v1/map/point/info",
                                     query: [.init(name: "point_id", value: String(point))], isDetail: true)
        return result.info
    }

    func icon(_ url: URL) async -> Data? {
        guard url.scheme == "https" else { return nil }
        let request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 10)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              response.mimeType?.hasPrefix("image/") == true, data.count <= 1_000_000 else { return nil }
        return data
    }

    /// 根分类和无附件的详情会返回空字符串。
    private static func httpsURL(_ value: String?) -> URL? {
        guard let value, let url = URL(string: value), url.scheme == "https", url.host != nil else { return nil }
        return url
    }

    private func fetch<Value: Decodable>(_ type: Value.Type, dataset: Dataset, path: String,
                                         query: [URLQueryItem] = [], isDetail: Bool = false) async throws -> Value {
        var components = URLComponents()
        components.scheme = "https"
        components.host = dataset.source.host
        components.path = "/common/map_user/ys_obc/" + path
        components.queryItems = [
            .init(name: "map_id", value: "2"),
            .init(name: "app_sn", value: "ys_obc"),
            .init(name: "lang", value: dataset.languageCode)
        ] + query
        guard let url = components.url else { throw MapRouteError("地图接口地址无效。") }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(dataset.source.referer, forHTTPHeaderField: "Referer")
        if isDetail { request.setValue("4.5", forHTTPHeaderField: "x-rpc-map_version") }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw MapRouteError("地图服务请求失败（HTTP \(code)）。")
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let envelope = try decoder.decode(Envelope<Value>.self, from: data)
        guard envelope.retcode == 0, let value = envelope.data else {
            throw MapRouteError("地图服务返回错误 \(envelope.retcode)：\(envelope.message)")
        }
        return value
    }
}
