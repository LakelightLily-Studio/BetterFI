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
        case skillCooldownHUD = 12
        case skillCooldownTeam = 13
        case skillCooldownNumber = 14
        case prepareMiniMapMask = 15
        case combatCondition = 16
        case combatSkills = 17
        case combatParty = 18
        case combatTeam = 19
        case combatWorld = 20
        case combatDamage = 21
        case comboProfiles = 22
        case sandroneOverheat = 23
        case combatElementalSkill = 24
        case routeMotion = 25
        case routeOre = 26
        case routeLocationHint = 27
        case trackRoute = 28
        case playerMapMarkers = 29
        case locateRouteCrop = 30
        case relocateRouteCrop = 31
        case trackRouteCrop = 32

        var usesRouteCrop: Bool {
            self == .locateRouteCrop || self == .relocateRouteCrop || self == .trackRouteCrop
        }
    }

    /// 路线和脚本即使误调了识别接口，也不能在原生方案下启动识别子进程。
    private let scheme: GameControlScheme
    private let scene: MapRouteScene
    private let method: String
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?

    init(scene: MapRouteScene, method: String, scheme: GameControlScheme = .betterGI) {
        self.scheme = scheme
        self.scene = scene
        self.method = method
    }

    /// 没有画面也可初始化小地图定位索引。
    func prepareMiniMapMask() async throws {
        let _: Bool = try await request(Bool.self, command: .prepareMiniMapMask, payload: Data())
    }

    func setRouteLocationHint(x: Double, y: Double) async throws {
        let _: Bool = try await request(Bool.self, command: .routeLocationHint, payload: JSONEncoder().encode([x, y]))
    }

    /// 传输一张图片并解码一条结果。
    func recognize<Result: Decodable & Sendable>(_ type: Result.Type, command: Command, image: CGImage) async throws -> Result {
        try requireVisualScheme()
        return try await request(type, command: command, payload: encode(image, command: command))
    }

    func chooseCombatAction(_ state: ConditionalCombatStrategy.Evaluation) async throws -> Int? {
        try await request(Int?.self, command: .combatCondition, payload: JSONEncoder().encode(state))
    }

    func comboProfiles(for party: [String]) async throws -> AutoComboPlanner.Profiles {
        try await request(AutoComboPlanner.Profiles.self, command: .comboProfiles, payload: JSONEncoder().encode(party))
    }

    /// 同时拦截无图的特征预热和位置提示请求。
    private func requireVisualScheme() throws {
        guard scheme == .betterGI else { throw MapRouteError("Faritone 模式禁止启动图像识别进程。") }
    }

    private func request<Result: Decodable & Sendable>(_ type: Result.Type, command: Command, payload: Data) async throws -> Result {
        do {
            try Task.checkCancellation()
            if command != .comboProfiles && command != .combatCondition { try requireVisualScheme() }
            try start()
            guard let input, let output else { throw MapRouteError("地图识别进程未启动。") }
            guard payload.count <= 16_000_000 else { throw MapRouteError("识别进程请求过大。") }
            var request = Data([command.rawValue])
            var length = UInt32(payload.count).littleEndian
            withUnsafeBytes(of: &length) { request.append(contentsOf: $0) }
            request.append(payload)

            let timeout: Duration = switch command {
            case .combatTarget, .combatCondition, .combatSkills, .combatParty, .combatTeam, .combatDamage, .comboProfiles, .sandroneOverheat,
                 .combatElementalSkill, .skillCooldownHUD, .skillCooldownTeam, .skillCooldownNumber: .seconds(3)
            case .interface, .quickTeleport, .routeMotion, .routeLocationHint: .seconds(5)
            case .combatWorld, .routeOre: .seconds(8)
            default: .seconds(45)
            }
            let deadline = ContinuousClock.now + timeout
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
                let responseLimit = command == .comboProfiles ? 262_144 : 4096
                guard response.count <= responseLimit else { throw MapRouteError("地图识别结果格式异常。") }
            }
            return try JSONDecoder().decode(type, from: response)
        } catch {
            close()
            throw error
        }
    }

    private func encode(_ image: CGImage, command: Command) throws -> Data {
        let sample: CGImage
        if command.usesRouteCrop {
            // 保留原窗口顶部和小地图的像素，由识别器用原始帧高判断标题栏。
            let height = min(image.height, max(Int(ceil(Double(image.height) * 0.24)),
                                               Int(ceil(Double(image.width) * 0.20))))
            guard let cropped = image.cropping(to: CGRect(x: 0, y: 0, width: image.width, height: height)) else {
                throw MapRouteError("无法裁剪路线小地图画面。")
            }
            sample = cropped
        } else {
            sample = switch command {
            case .skillCooldownHUD, .skillCooldownTeam, .combatSkills, .combatParty, .combatTeam, .combatElementalSkill:
                try normalizedSkillFrame(image)
            default: image
            }
        }
        let encoded = NSMutableData()
        let lossless = command.usesRouteCrop || command == .combatTarget || command == .combatDamage || command == .sandroneOverheat
            || command == .fishingInterface || command == .skillCooldownNumber
        let format = lossless ? UTType.png : UTType.jpeg
        guard let destination = CGImageDestinationCreateWithData(encoded, format.identifier as CFString, 1, nil) else {
            throw MapRouteError("无法创建地图识别帧。")
        }
        let properties = lossless ? nil : [kCGImageDestinationLossyCompressionQuality: 0.96] as CFDictionary
        CGImageDestinationAddImage(destination, sample, properties)
        guard CGImageDestinationFinalize(destination), encoded.length <= 16_000_000 else {
            throw MapRouteError("无法编码地图识别帧。")
        }
        guard command.usesRouteCrop else { return encoded as Data }
        var height = UInt32(image.height).littleEndian
        var payload = withUnsafeBytes(of: &height) { Data($0) }
        payload.append(encoded as Data)
        return payload
    }

    /// 识别与浮层共用的冷却截图尺寸，Retina 截图先限制在原版 HUD 模板的尺度。
    nonisolated static func skillFrameSize(_ image: CGImage) -> CGSize {
        let scale = min(1, 1920 / Double(image.width), 1200 / Double(image.height))
        return CGSize(width: (Double(image.width) * scale).rounded(), height: (Double(image.height) * scale).rounded())
    }

    /// 将原版出战角色战技数字区域映射回当前截图像素。
    nonisolated static func skillNumberImage(_ image: CGImage) -> CGImage? {
        let size = skillFrameSize(image)
        let scale = min(size.width / 1920, 1)
        let transform = CGAffineTransform(scaleX: Double(image.width) / size.width, y: Double(image.height) / size.height)
        let rect = CGRect(x: size.width - 241 * scale, y: size.height - 97 * scale,
                          width: 41 * scale, height: 18 * scale).applying(transform).integral
        return image.cropping(to: rect)
    }

    private func normalizedSkillFrame(_ image: CGImage) throws -> CGImage {
        let size = Self.skillFrameSize(image)
        guard Int(size.width) != image.width || Int(size.height) != image.height else { return image }
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw MapRouteError("无法调整冷却识别画面的尺寸。")
        }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(origin: .zero, size: size))
        guard let sample = context.makeImage() else { throw MapRouteError("无法生成冷却识别画面。") }
        return sample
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
        if scheme == .faritone {
            worker.executableURL = resources.appending(path: "CombatLogic/BetterFI.CombatLogic")
            worker.arguments = []
        }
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
