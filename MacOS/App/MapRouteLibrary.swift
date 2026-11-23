import CryptoKit
import Foundation

/// 路线库和调度器共同使用的本地目录。脚本按原版相对路径访问导入的路线。
enum MapRouteLibrary {
    static let root = URL.applicationSupportDirectory.appending(path: "BetterGI Mac", directoryHint: .isDirectory)
    static let routes = root.appending(path: "AutoPathing", directoryHint: .isDirectory)

    static func read(_ url: URL) throws -> MapRoute {
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        return try MapRoute(data: Data(contentsOf: url))
    }

    static func save(_ route: MapRoute, to url: URL) throws {
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try route.encoded().write(to: url, options: .atomic)
    }

    /// 导入配置组路线时保留同名文件，只有正文相同才复用原路径。
    static func importRoute(_ route: MapRoute, named input: String) throws -> String {
        let stem = URL(filePath: input).deletingPathExtension().lastPathComponent
        let name = stem.isEmpty ? "路线" : stem
        let data = try route.encoded()
        try FileManager.default.createDirectory(at: routes, withIntermediateDirectories: true)
        for index in 1...1000 {
            let candidate = index == 1 ? name + ".json" : "\(name)-\(index).json"
            let url = try resolve(candidate, under: routes)
            if let existing = try? Data(contentsOf: url), existing == data { return candidate }
            if !FileManager.default.fileExists(atPath: url.path) {
                try data.write(to: url, options: [.atomic])
                return candidate
            }
        }
        throw MapRouteError("路线库中存在过多同名文件。")
    }

    /// 只解析库或脚本项目下的相对路径。支持原版脚本使用的反斜杠分隔符。
    static func resolve(_ relative: String, under directory: URL) throws -> URL {
        let path = relative.replacingOccurrences(of: "\\", with: "/")
        let rootURL = directory.resolvingSymlinksInPath().standardizedFileURL
        let candidate = rootURL.appending(path: path).resolvingSymlinksInPath().standardizedFileURL
        let rootPath = rootURL.path
        guard !path.hasPrefix("/"), !path.contains("\0"),
              candidate.path == rootPath || candidate.path.hasPrefix(rootPath + "/") else {
            throw MapRouteError("路线相对路径超出了所选目录。")
        }
        return candidate
    }

    static func key(for route: MapRoute) throws -> String {
        let digest = SHA256.hash(data: try route.encoded())
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
