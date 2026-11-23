import Foundation

/// 将路线文件、识别和执行的错误原文显示在任务状态栏。
struct MapRouteError: LocalizedError {
    let message: String

    init(_ message: String) { self.message = message }

    var errorDescription: String? { message }
}
