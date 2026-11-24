import Foundation

/// 新安装使用 BetterFI 目录，已有安装继续读写原目录中的名单、路线和调度器数据。
enum BetterFIPaths {
    static let applicationSupport: URL = {
        let parent = URL.applicationSupportDirectory
        let current = parent.appending(path: "BetterFI", directoryHint: .isDirectory)
        let legacy = parent.appending(path: "BetterGI Mac", directoryHint: .isDirectory)
        let files = FileManager.default
        var isDirectory: ObjCBool = false
        if !files.fileExists(atPath: current.path),
           files.fileExists(atPath: legacy.path, isDirectory: &isDirectory), isDirectory.boolValue {
            return legacy
        }
        return current
    }()
}
