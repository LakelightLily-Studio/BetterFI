import Foundation

/// 持久化保存自动拾取的过滤设置，避免重启后恢复为默认值。
struct PickFilterSettings: Codable, Sendable {
    var nameFilterEnabled = true
    var mode: PickNameFilter.Mode = .blacklist
    var skipNonPickIcons = true
    var blacklistAllowedEnabled = false
    var whitelistExcludedEnabled = true
    var ignoredKeywords = ""
    var blacklistExcludedNames = ""
    var blacklistFuzzyNames = ""
    var blacklistAllowedNames = ""
    var whitelistExcludedNames = ""
    var whitelistAllowedNames = ""

    /// 读取上次保存的设置；文件不存在或格式损坏时返回 nil。
    static func load() -> Self? {
        guard let url = fileURL else { return nil }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    /// 以原子写入保存设置，避免应用退出时留下半个文件。
    func save() {
        guard let url = Self.fileURL else { return }
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    /// 设置文件位于应用支持目录，和 Windows 的用户名单目录互不影响。
    private static var fileURL: URL? {
        guard let directory = FileManager.default.urls(for: .applicationSupportDirectory,
                                                       in: .userDomainMask).first else {
            return nil
        }
        return directory.appending(path: "BetterGI Mac/PickFilterSettings.json")
    }
}
