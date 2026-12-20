import Foundation

/// 启动并管理独立的 Faritone 中继进程。
///
/// Faritone 仍由独立安装包提供，BetterFI 只负责在选择原生方案后启动它，
/// 不把 Faritone 的实现或二进制纳入自身源码。已有中继由锁文件协调，
/// 本管理器只会终止自己启动的进程。
@MainActor
final class FaritoneRelayManager {
    private var process: Process?
    private var didLaunchProcess = false

    /// 启动已安装的中继。找不到中继时返回提示，不阻止 BetterFI 使用其他方案。
    func start() -> String? {
        if let process, process.isRunning { return nil }

        guard let executable = Self.executableURL() else {
            return "未找到 Faritone 中继。请先安装与当前 BetterFI 版本配套的 Faritone。"
        }

        let child = Process()
        child.executableURL = executable
        child.arguments = ["--watch"]
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        child.terminationHandler = { [weak self] terminated in
            Task { @MainActor in
                guard let self, self.process === terminated else { return }
                self.process = nil
                self.didLaunchProcess = false
            }
        }
        do {
            try child.run()
            process = child
            didLaunchProcess = true
            return nil
        } catch {
            return "无法启动 Faritone 中继：\(error.localizedDescription)"
        }
    }

    /// 仅结束本管理器启动的中继，不影响用户已经运行的中继。
    func stop() {
        guard didLaunchProcess, let process else { return }
        if process.isRunning { process.terminate() }
        self.process = nil
        didLaunchProcess = false
    }

    private static func executableURL() -> URL? {
        let files = FileManager.default
        var candidates: [URL] = []
        if let configured = ProcessInfo.processInfo.environment["FARITONE_RELAY_PATH"], !configured.isEmpty {
            candidates.append(URL(fileURLWithPath: configured))
        }
        if let bundled = Bundle.main.resourceURL {
            candidates.append(bundled.appending(path: "Faritone/FaritoneRelay"))
        }
        candidates.append(URL.applicationSupportDirectory
            .appending(path: "Faritone/FaritoneRelay"))
        candidates.append(URL(fileURLWithPath: NSHomeDirectory())
            .appending(path: "Library/Containers/io.playcover.PlayCover/Faritone/FaritoneRelay"))
        return candidates.first { files.isExecutableFile(atPath: $0.path) }
    }
}
