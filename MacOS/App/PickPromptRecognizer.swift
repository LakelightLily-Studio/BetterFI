import CoreGraphics
import Darwin
import Foundation

/// 在一次任务内复用识别进程，通过管道传输缩小后的灰度像素。
actor PickPromptRecognizer {
    private let resources: URL?
    private var process: Process?
    private var input: Pipe?
    private var output: Pipe?
    private var templateName: String?

    init(resources: URL? = Bundle.main.resourceURL) {
        self.resources = resources
    }

    func close() {
        try? input?.fileHandleForWriting.close()
        try? output?.fileHandleForReading.close()
        if let process, process.isRunning {
            process.terminate()
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        process = nil
        input = nil
        output = nil
        templateName = nil
    }

    func detect(in image: CGImage, pickKey: String = "F") async throws -> PickPrompt {
        try Task.checkCancellation()
        do {
            try startIfNeeded(templateName: pickKey)
            let scale = min(1080 / Double(image.height), 1)
            let width = Int((Double(image.width) * scale).rounded())
            let height = Int((Double(image.height) * scale).rounded())
            guard width >= 800, width <= 3888, height >= 450, height <= 1080,
                  (1.25...3.6).contains(Double(image.width) / Double(image.height)) else {
                throw failure("游戏画面尺寸超出识别范围。")
            }
            var pixels = Data(count: width * height)
            try pixels.withUnsafeMutableBytes { buffer in
                guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                              bitsPerComponent: 8, bytesPerRow: width,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
                    throw failure("无法转换游戏画面。")
                }
                context.interpolationQuality = .medium
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            var request = Data()
            for dimension in [width, height] {
                var value = UInt32(dimension).littleEndian
                withUnsafeBytes(of: &value) { request.append(contentsOf: $0) }
            }
            request.append(pixels)
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(3)
            guard let input, let output else { throw failure("识别进程未启动。") }
            var sent = 0
            while sent < request.count {
                try check(deadline: deadline)
                let count = request.withUnsafeBytes { buffer in
                    Darwin.write(input.fileHandleForWriting.fileDescriptor, buffer.baseAddress!.advanced(by: sent), request.count - sent)
                }
                if count > 0 { sent += count }
                else if count < 0 && errno != EAGAIN && errno != EINTR { throw failure("识别进程已断开。") }
                else { try await Task.sleep(for: .microseconds(100)) }
            }

            var response = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while !response.contains(10) {
                try check(deadline: deadline)
                let count = Darwin.read(output.fileHandleForReading.fileDescriptor, &buffer, buffer.count)
                if count > 0 { response.append(contentsOf: buffer.prefix(count)) }
                else if count == 0 { throw failure("识别进程已退出。") }
                else if errno != EAGAIN && errno != EINTR { throw failure("读取识别结果失败。") }
                else { try await Task.sleep(for: .milliseconds(2)) }
                guard response.count <= 4096 else { throw failure("识别结果格式异常。") }
            }
            let prompt = try JSONDecoder().decode(PickPrompt.self, from: response)
            return prompt.scaled(xScale: Double(image.width) / Double(width),
                                 yScale: Double(image.height) / Double(height))
        } catch {
            close()
            throw error
        }
    }

    private func startIfNeeded(templateName: String) throws {
        if let process, process.isRunning, self.templateName == templateName { return }
        close()
        guard let resources else { throw CocoaError(.fileNoSuchFile) }
        let template = resources.appending(path: "\(templateName).png")
        guard FileManager.default.fileExists(atPath: template.path) else {
            throw failure("缺少 \(templateName) 键的识别模板。")
        }
        let worker = Process()
        let input = Pipe()
        let output = Pipe()
        worker.executableURL = resources.appending(path: "Recognition/BetterGI.Mac.Recognition")
        worker.arguments = ["--stream", template.path]
        worker.standardInput = input
        worker.standardOutput = output
        worker.standardError = FileHandle.nullDevice
        try worker.run()
        self.process = worker
        self.input = input
        self.output = output
        self.templateName = templateName
        try input.fileHandleForReading.close()
        try output.fileHandleForWriting.close()
        for descriptor in [input.fileHandleForWriting.fileDescriptor, output.fileHandleForReading.fileDescriptor] {
            guard fcntl(descriptor, F_SETFL, O_NONBLOCK) != -1 else { throw failure("无法配置识别管道。") }
        }
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            throw failure("无法配置识别管道中断处理。")
        }
    }

    private func check(deadline: ContinuousClock.Instant) throws {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw failure("识别超时，任务已停止。") }
    }

    private func failure(_ message: String) -> NSError {
        NSError(domain: "io.bettergi.mac.recognition", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
