import Foundation

/// 官方公开仓库的路线索引。正文按选择从生成索引时的提交下载。
enum MapRouteRepository {
    struct Entry: Identifiable, Sendable {
        let components: [String]
        let author: String
        let description: String

        var id: String { components.joined(separator: "/") }
        var fileName: String { components.last ?? "路线.json" }
        var folder: String { components.dropLast().joined(separator: "/") }
        var category: String { components.first ?? "" }
    }

    struct Catalog: Sendable {
        let revision: String
        let entries: [Entry]
    }

    private struct Index: Decodable {
        struct Build: Decodable { let sourceCommit: String }
        let build: Build
        let indexes: [Node]
    }

    private struct Node: Decodable {
        let name: String
        let type: String
        let children: [Node]?
        let author: String?
        let description: String?

        func routes(in parent: [String]) -> [Entry] {
            guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\\"),
                  !name.contains("\0") else { return [] }
            let path = parent + [name]
            if type == "directory" { return (children ?? []).flatMap { $0.routes(in: path) } }
            guard type == "file", name.lowercased().hasSuffix(".json") else { return [] }
            return [Entry(components: path, author: author ?? "", description: description ?? "")]
        }
    }

    static let homepage = URL(string: "https://github.com/babalae/bettergi-scripts-list/tree/main/repo/pathing")!
    private static let raw = URL(string: "https://raw.githubusercontent.com/babalae/bettergi-scripts-list")!

    static func decode(_ data: Data) throws -> Catalog {
        let index = try JSONDecoder().decode(Index.self, from: data)
        let revision = index.build.sourceCommit
        guard revision.utf8.count == 40, revision.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let pathing = index.indexes.first(where: { $0.name == "pathing" && $0.type == "directory" }) else {
            throw MapRouteError("官方脚本仓库索引缺少路线或提交版本。")
        }
        var paths: Set<String> = []
        let entries = (pathing.children ?? []).flatMap { $0.routes(in: []) }.filter { paths.insert($0.id).inserted }
        return Catalog(revision: revision, entries: entries)
    }

    static func load() async throws -> Catalog {
        try decode(await fetch(raw.appending(path: "main/repo.json"), limit: 24_000_000))
    }

    static func download(_ entry: Entry, revision: String) async throws -> MapRoute {
        let base = raw.appending(component: revision).appending(path: "repo/pathing")
        let url = entry.components.reduce(base) { $0.appending(component: $1) }
        return try await MapRoute(data: fetch(url, limit: 8_000_000))
    }

    private static func fetch(_ url: URL, limit: Int) async throws -> Data {
        let (bytes, response) = try await URLSession.shared.bytes(for: URLRequest(url: url, timeoutInterval: 30))
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              response.url?.scheme == "https", response.url?.host == raw.host else {
            throw MapRouteError("无法读取官方脚本仓库。HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)。")
        }
        guard response.expectedContentLength <= limit else { throw MapRouteError("仓库文件大小超出可导入范围。") }
        var data = Data()
        if response.expectedContentLength > 0 { data.reserveCapacity(Int(response.expectedContentLength)) }
        for try await byte in bytes {
            guard data.count < limit else { throw MapRouteError("仓库文件大小超出可导入范围。") }
            data.append(byte)
        }
        return data
    }
}
