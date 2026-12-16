import CryptoKit
import Foundation

/// 路线库和调度器共同使用的本地目录。脚本按原版相对路径访问导入的路线。
enum MapRouteLibrary {
    static let root = BetterFIPaths.applicationSupport
    static let routes = root.appending(path: "AutoPathing", directoryHint: .isDirectory)

    struct Node: Identifiable, Sendable {
        let url: URL
        let children: [Node]?

        var id: URL { url }
        var isDirectory: Bool { children != nil }
        var name: String { isDirectory ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent }
    }

    /// 保留路线的目录层级，只索引本地 JSON 和目录，不跟随符号链接。
    static func tree(in directory: URL = routes) throws -> [Node] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey]
        let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys),
                                                               options: [.skipsHiddenFiles])
        let nodes: [Node] = try urls.compactMap { url in
            let attributes = try url.resourceValues(forKeys: keys)
            guard attributes.isSymbolicLink != true, attributes.isPackage != true else { return nil }
            if attributes.isDirectory == true { return Node(url: url, children: try tree(in: url)) }
            guard attributes.isRegularFile == true, url.pathExtension.lowercased() == "json" else { return nil }
            return Node(url: url, children: nil)
        }
        return nodes.sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    /// 任务目录的删除可通过 Finder 恢复。操作前重新核验路径及目录层级。
    static func moveToTrash(_ node: Node) throws {
        let rootPath = routes.standardizedFileURL.path(percentEncoded: false)
        let url = node.url.standardizedFileURL
        let path = url.path(percentEncoded: false)
        guard path.hasPrefix(rootPath + "/") else { throw MapRouteError("只可移除任务目录中的项目。") }
        let relative = String(path.dropFirst(rootPath.count + 1))
        let expected = routes.resolvingSymlinksInPath().appending(path: relative).standardizedFileURL.path
        guard try resolve(relative, under: routes).path == expected else {
            throw MapRouteError("任务目录中的项目已移动，请刷新后重试。")
        }
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    static func read(_ url: URL) throws -> MapRoute {
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        var route = try MapRoute(data: Data(contentsOf: url))
        let base = routes.resolvingSymlinksInPath().path(percentEncoded: false) + "/"
        let resolved = url.resolvingSymlinksInPath().path(percentEncoded: false)
        if resolved.hasPrefix(base) {
            route.libraryPath = resolved.dropFirst(base.count).split(separator: "/").map(String.init)
        }
        return route
    }

    static func save(_ route: MapRoute, to url: URL) throws {
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try route.encoded().write(to: url, options: .atomic)
    }

    /// 导入配置组路线时保留同名文件，只有正文相同才复用原路径。
    static func importRoute(_ route: MapRoute, named input: String, subdirectory: String? = nil) throws -> String {
        let stem = URL(filePath: input).deletingPathExtension().lastPathComponent
        let name = stem.isEmpty ? "路线" : stem
        let data = try route.encoded()
        let directory = try subdirectory.map { try resolve($0, under: routes) } ?? routes
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for index in 1...1000 {
            let candidate = index == 1 ? name + ".json" : "\(name)-\(index).json"
            let relativePath = subdirectory.map { $0 + "/" + candidate } ?? candidate
            let url = try resolve(relativePath, under: routes)
            if let existing = try? read(url), try existing.encoded() == data { return relativePath }
            if !FileManager.default.fileExists(atPath: url.path) {
                try data.write(to: url, options: [.atomic])
                return relativePath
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
