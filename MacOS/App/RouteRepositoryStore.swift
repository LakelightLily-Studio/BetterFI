import Foundation

/// The repository is a replaceable cache. Imported tasks and subscriptions live outside it.
actor RouteRepositoryStore {
    static let shared = RouteRepositoryStore()
    private let root = MapRouteLibrary.root.appending(path: "Repos/bettergi-scripts-list")
    private let manifest = MapRouteLibrary.root.appending(path: "MapSubscriptions.json")
    private let fm = FileManager.default

    func age() -> Int? {
        guard let date = try? root.appending(path: "repo.json").resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return nil }
        return Int(-date.timeIntervalSinceNow / 86400)
    }
    func reset() throws {
        if fm.fileExists(atPath: root.path) { try fm.trashItem(at: root, resultingItemURL: nil) }
    }

    private func run(_ tool: String, _ args: [String], auth: String? = nil) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = args
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        var env = ["PATH": "/usr/bin:/bin", "GIT_TERMINAL_PROMPT": "0", "GIT_CONFIG_GLOBAL": "/dev/null",
                   "GIT_CONFIG_NOSYSTEM": "1", "GIT_ALLOW_PROTOCOL": "https"]
        if let auth {
            env["GIT_CONFIG_COUNT"] = "1"
            env["GIT_CONFIG_KEY_0"] = "http.extraHeader"
            env["GIT_CONFIG_VALUE_0"] = "Authorization: Basic " + auth
        }
        process.environment = env
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw MapRouteError("更新失败，请检查仓库地址、网络或 ZIP 文件。") }
    }

    func refresh(url: String, user: String, token: String, archive: URL? = nil) throws {
        let folder = root.deletingLastPathComponent()
        let temp = folder.appending(component: UUID().uuidString)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        if let archive {
            let scoped = archive.startAccessingSecurityScopedResource()
            defer { if scoped { archive.stopAccessingSecurityScopedResource() } }
            try run("/usr/bin/bsdtar", ["-xf", archive.path, "-C", temp.path, "--no-same-owner", "--no-same-permissions"])
        } else {
            guard let address = URL(string: url), address.scheme == "https", address.host != nil,
                  address.user == nil, address.password == nil else { throw MapRouteError("请填写 HTTPS 仓库地址。") }
            let auth = token.isEmpty ? nil : Data("\(user):\(token)".utf8).base64EncodedString()
            try run("/usr/bin/git", ["-c","http.followRedirects=false","clone","--depth=1","--no-tags","--",address.absoluteString,temp.path], auth: auth)
        }
        guard let walk = fm.enumerator(at: temp, includingPropertiesForKeys: [.isSymbolicLinkKey]) else {
            throw MapRouteError("无法读取脚本目录。")
        }
        var source: URL?
        for case let file as URL in walk {
            guard try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
                throw MapRouteError("脚本包内不能包含符号链接。")
            }
            if file.lastPathComponent == "repo.json" && fm.fileExists(atPath: file.deletingLastPathComponent().appending(path: "repo/pathing").path) {
                source = file.deletingLastPathComponent()
            }
        }
        guard let source, try JSONSerialization.jsonObject(with: Data(contentsOf: source.appending(path:"repo.json"))) is [String:Any]
        else { throw MapRouteError("缺少有效的 repo.json 或 repo/pathing。") }
        let old = folder.appending(component: UUID().uuidString)
        let replace = fm.fileExists(atPath: root.path)
        if replace { try fm.moveItem(at: root, to: old) }
        do { try fm.moveItem(at: source, to: root) }
        catch { if replace { try? fm.moveItem(at: old, to: root) }; throw error }
        if replace { try? fm.removeItem(at: old) }
    }

    func subscriptions() throws -> [String] {
        guard fm.fileExists(atPath: manifest.path) else { return [] }
        return try JSONDecoder().decode([String].self, from: Data(contentsOf: manifest))
    }
    func index() throws -> String {
        try String(contentsOf: root.appending(path: "repo.json"), encoding: .utf8)
    }
    func clearUpdates(_ path: String) throws {
        let url = root.appending(path: "repo.json")
        guard var index = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String:Any],
              let nodes = index["indexes"] as? [[String:Any]] else { throw MapRouteError("仓库索引无效。") }
        func clear(_ rows: [[String:Any]], _ parts: ArraySlice<Substring>) -> [[String:Any]] {
            rows.map { row in
                if let first = parts.first, row["name"] as? String != String(first) { return row }
                var item = row
                if parts.count <= 1 && item["hasUpdate"] != nil { item["hasUpdate"] = false }
                if let children = item["children"] as? [[String:Any]] { item["children"] = clear(children, parts.dropFirst()) }
                return item
            }
        }
        index["indexes"] = clear(nodes, path.split(separator: "/")[...])
        try JSONSerialization.data(withJSONObject: index).write(to: url, options: .atomic)
    }
    func read(_ path: String) throws -> String {
        let url = try MapRouteLibrary.resolve(path.removingPercentEncoding ?? path, under: root.appending(path: "repo"))
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 12_000_000 else { return "404" }
        if ["png","jpg","jpeg","webp","gif","svg","ico","bmp"].contains(url.pathExtension.lowercased()) {
            return try Data(contentsOf: url).base64EncodedString()
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    static func paths(_ uri: String) throws -> [String] {
        guard uri.lowercased().hasPrefix("bettergi://script?import="),
              let encoded = URLComponents(string: uri)?.queryItems?.first?.value,
              let bytes = Data(base64Encoded: encoded), let json = String(data: bytes, encoding: .utf8)?.removingPercentEncoding
        else { throw MapRouteError("无法识别脚本订阅链接。") }
        return try JSONDecoder().decode([String].self, from: Data(json.utf8))
    }

    func install(_ paths: [String]) throws -> Int {
        guard !paths.isEmpty else { throw MapRouteError("还没有订阅的脚本。") }
        var saved = Set(try subscriptions())
        let mapping = ["pathing":"AutoPathing","js":"JsScript","combat":"AutoFight","tcg":"AutoGeniusInvokation"]
        let backup = MapRouteLibrary.root.appending(path: "Backup/ScriptUpdate").appending(component: UUID().uuidString)
        var copies: [(URL, URL, String)] = []
        for item in paths {
            let parts = item.replacingOccurrences(of: "\\", with: "/").split(separator: "/").map(String.init)
            guard let key = parts.first, let kind = mapping[key], !parts.contains(".."), !parts.contains(".") else {
                throw MapRouteError("订阅路径无效。")
            }
            let relative = parts.dropFirst().joined(separator: "/")
            let source = try MapRouteLibrary.resolve(relative, under: root.appending(path:"repo").appending(component:key))
            var folder: ObjCBool = false
            guard fm.fileExists(atPath: source.path, isDirectory: &folder) else { throw MapRouteError("仓库缺少 \(item)") }
            let files = folder.boolValue ? try fm.subpathsOfDirectory(atPath: source.path) : [""]
            for file in files {
                let path = [relative, file].filter { !$0.isEmpty }.joined(separator: "/")
                let src = file.isEmpty ? source : try MapRouteLibrary.resolve(file, under: source)
                let attrs = try src.resourceValues(forKeys: [.isRegularFileKey,.isSymbolicLinkKey])
                guard attrs.isRegularFile == true, attrs.isSymbolicLink != true else { continue }
                let dst = try MapRouteLibrary.resolve(path, under: MapRouteLibrary.root.appending(component: kind))
                copies.append((src,dst,kind + "/" + path))
            }
            saved.insert(parts.joined(separator: "/"))
        }
        for (src,dst,path) in copies {
            if fm.fileExists(atPath:dst.path) {
                let original = backup.appending(path:path)
                try fm.createDirectory(at: original.deletingLastPathComponent(), withIntermediateDirectories:true)
                if !fm.fileExists(atPath: original.path) { try fm.copyItem(at: dst, to: original) }
            }
            try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories:true)
            try Data(contentsOf: src).write(to: dst, options:.atomic)
        }
        try JSONEncoder().encode(saved.sorted()).write(to: manifest, options:.atomic)
        return copies.count
    }
}
