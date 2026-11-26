import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 每次路线任务在一个子进程内复用地图特征，取消和超时会终止进程。
actor MapRecognitionWorker {
    /// 与地图识别器的命令字节一一对应。
    enum Command: UInt8 {
        case locate = 0
        case mapBounds = 1
        case interface = 2
        case relocate = 3
        case actionInterface = 4
        case combatTarget = 5
        case fishingInterface = 6
        case fish = 7
        case heading = 8
        case quickTeleport = 9
        case mapMask = 10
        case mapMaskWithMiniMap = 11
    }

    private let scene: MapRouteScene
    private let method: String
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?

    init(scene: MapRouteScene, method: String) {
        self.scene = scene
        self.method = method
    }

    /// 传输一张图片并解码一条结果，第一帧允许加载地图资源。
    func recognize<Result: Decodable & Sendable>(_ type: Result.Type, command: Command, image: CGImage) async throws -> Result {
        do {
            try Task.checkCancellation()
            try start()
            guard let input, let output else { throw MapRouteError("地图识别进程未启动。") }
            let encoded = NSMutableData()
            let lossless = command == .combatTarget || command == .fishingInterface
            let format = lossless ? UTType.png : UTType.jpeg
            guard let destination = CGImageDestinationCreateWithData(encoded, format.identifier as CFString, 1, nil) else {
                throw MapRouteError("无法创建地图识别帧。")
            }
            let properties = lossless ? nil : [kCGImageDestinationLossyCompressionQuality: 0.96] as CFDictionary
            CGImageDestinationAddImage(destination, image, properties)
            guard CGImageDestinationFinalize(destination), encoded.length <= 16_000_000 else {
                throw MapRouteError("无法编码地图识别帧。")
            }
            var request = Data([command.rawValue])
            var length = UInt32(encoded.length).littleEndian
            withUnsafeBytes(of: &length) { request.append(contentsOf: $0) }
            request.append(encoded as Data)

            let deadline = ContinuousClock.now + .seconds(command == .interface || command == .quickTeleport ? 5 : 45)
            var sent = 0
            while sent < request.count {
                try check(deadline)
                let count = request.withUnsafeBytes { buffer in
                    Darwin.write(input.fileDescriptor, buffer.baseAddress!.advanced(by: sent), request.count - sent)
                }
                if count > 0 { sent += count }
                else if count < 0 && errno != EAGAIN && errno != EINTR { throw MapRouteError("地图识别进程已断开。") }
                else { try await Task.sleep(for: .milliseconds(1)) }
            }

            var response = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while !response.contains(10) {
                try check(deadline)
                let count = Darwin.read(output.fileDescriptor, &buffer, buffer.count)
                if count > 0 { response.append(contentsOf: buffer.prefix(count)) }
                else if count == 0 { throw MapRouteError("地图识别进程已退出。请检查地图资源和运行库。") }
                else if errno != EAGAIN && errno != EINTR { throw MapRouteError("读取地图识别结果失败。") }
                else { try await Task.sleep(for: .milliseconds(4)) }
                guard response.count <= 4096 else { throw MapRouteError("地图识别结果格式异常。") }
            }
            return try JSONDecoder().decode(type, from: response)
        } catch {
            close()
            throw error
        }
    }

    /// 关闭两端管道并释放地图和 OpenCV 进程的内存。
    func close() {
        try? input?.close()
        try? output?.close()
        if let process, process.isRunning {
            process.terminate()
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        process = nil
        input = nil
        output = nil
    }

    private func start() throws {
        if let process, process.isRunning { return }
        close()
        guard let resources = Bundle.main.resourceURL else { throw MapRouteError("找不到应用资源目录。") }
        let recognition = resources.appending(path: "Recognition", directoryHint: .isDirectory)
        let worker = Process()
        worker.executableURL = recognition.appending(path: "BetterFI.Mac.Recognition")
        worker.arguments = ["--map-stream", recognition.appending(path: "MapAssets").path,
                            resources.appending(path: "Teleport").path, scene.rawValue, method]
        let request = Pipe()
        let response = Pipe()
        worker.standardInput = request
        worker.standardOutput = response
        worker.standardError = FileHandle.standardError
        try worker.run()
        process = worker
        input = request.fileHandleForWriting
        output = response.fileHandleForReading
        try request.fileHandleForReading.close()
        try response.fileHandleForWriting.close()
        for descriptor in [request.fileHandleForWriting.fileDescriptor, response.fileHandleForReading.fileDescriptor] {
            guard fcntl(descriptor, F_SETFL, O_NONBLOCK) != -1 else { throw MapRouteError("无法配置地图识别管道。") }
        }
        guard fcntl(request.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            throw MapRouteError("无法配置地图识别管道中断处理。")
        }
    }

    private func check(_ deadline: ContinuousClock.Instant) throws {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw MapRouteError("地图识别超时。") }
    }
}
