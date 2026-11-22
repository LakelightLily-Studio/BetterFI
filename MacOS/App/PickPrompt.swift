import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 调用复用 BetterGI 模板匹配代码的 .NET 识别进程。
struct PickPrompt: Decodable, Sendable {
    let detected: Bool
    let score: Double

    static func detect(in frame: CGImage) async throws -> Self {
        let detection = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            guard let resources = Bundle.main.resourceURL else {
                throw CocoaError(.fileNoSuchFile)
            }
            let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: directory) }

            let screenshot = directory.appending(path: "frame.png")
            guard let imageFile = CGImageDestinationCreateWithURL(screenshot as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
            CGImageDestinationAddImage(imageFile, frame, nil)
            guard CGImageDestinationFinalize(imageFile) else { throw CocoaError(.fileWriteUnknown) }

            let recognizer = Process()
            recognizer.executableURL = resources.appending(path: "Recognition/BetterGI.Mac.Recognition")
            recognizer.arguments = [screenshot.path, resources.appending(path: "F.png").path]
            let output = Pipe()
            recognizer.standardOutput = output
            recognizer.standardError = output
            try recognizer.run()
            defer {
                if recognizer.isRunning {
                    recognizer.terminate()
                    if recognizer.isRunning { kill(recognizer.processIdentifier, SIGKILL) }
                }
            }
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(3)
            while recognizer.isRunning {
                try Task.checkCancellation()
                guard clock.now < deadline else {
                    throw NSError(domain: "io.bettergi.mac.recognition", code: 2,
                                  userInfo: [NSLocalizedDescriptionKey: "识别超时，任务已停止。"])
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            let result = output.fileHandleForReading.readDataToEndOfFile()
            recognizer.waitUntilExit()
            guard recognizer.terminationStatus == 0 else {
                let reason = String(decoding: result, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                throw NSError(domain: "io.bettergi.mac.recognition", code: Int(recognizer.terminationStatus),
                              userInfo: [NSLocalizedDescriptionKey: reason.isEmpty ? "识别进程已退出。" : reason])
            }
            return try JSONDecoder().decode(Self.self, from: result)
        }
        return try await withTaskCancellationHandler {
            try await detection.value
        } onCancel: {
            detection.cancel()
        }
    }
}
