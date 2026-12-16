import Foundation

/// 将路线文件、识别和执行的错误原文显示在任务状态栏。
struct MapRouteError: LocalizedError {
    let message: String

    init(_ message: String) { self.message = message }

    var errorDescription: String? { message }
}

/// 神像恢复会中断当前路径段，执行器可从本段传送点恢复。
struct MapRouteRecovered: LocalizedError {
    var errorDescription: String? { "已到达七天神像并等待恢复。" }
}
