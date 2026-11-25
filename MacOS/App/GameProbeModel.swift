import AppKit
import Carbon.HIToolbox
import Observation
import UniformTypeIdentifiers

/// 管理截图、单次操作和前台自动拾取，保证同一时间只有一个任务运行。
@MainActor
@Observable
final class GameProbeModel {
    /// 截图器后台检测到的游戏运行状态。
    enum GameAvailability: String {
        case notRunning
        case windowUnavailable
        case ready
    }

    /// 主窗口右下角显示的可关闭提示。
    struct Toast: Identifiable {
        let id = UUID()
        let message: String
    }

    let maps = MapWorkspace()
    private(set) var status = "正在检查连接…"
    private(set) var frame: CGImage?
    private(set) var hasGame = false
    private static let captureStartWarningText = "请先启动原神或指定原神窗口！"
    private static let genshinDetectionWarningText = "未检测到原神.app！"
    private(set) var toast: Toast?
    private var captureConnection: (window: PlayCoverGame.WindowTarget, app: NSRunningApplication)?
    /// 按用户的选窗偏好缓存拾取源，包括自动回退到主窗口的情况。
    private var gameCaptureSource: (window: PlayCoverGame.WindowSource, preferredID: CGWindowID?)?
    var captureStarted: Bool { captureConnection != nil }
    /// 持续取帧不可用时的截图复查间隔，单位为毫秒。
    private(set) var triggerInterval = 50
    private static let triggerIntervalKey = "RealtimeTriggerIntervalMilliseconds"
    private static let linkedStartEnabledKey = "LinkedStartGenshinEnabled"
    private static let autoPickEnabledKey = "AutoPickEnabled"
    private static let autoPickKeyKey = "AutoPickKey"
    static let autoPickKeys = ["F", "E", "G"]
    private static let genshinInstallModeKey = "GenshinInstallMode"
    private static let genshinCustomInstallPathKey = "GenshinCustomInstallationPath"
    private static let legacyGenshinInstallPathKey = "GenshinInstallationPath"
    private enum GenshinInstallMode: String {
        case automatic
        case custom
    }
    private var genshinInstallMode = GenshinInstallMode.automatic
    /// 自动检测到的原神应用路径，空字符串表示没有检测到。
    private(set) var detectedGenshinInstallPath = ""
    /// 用户通过浏览按钮自定义的原神应用路径。
    private(set) var customGenshinInstallPath = ""
    /// 启动截图器时是否在原神未运行时自动启动所选应用。
    var linkedStartEnabled = false {
        didSet { UserDefaults.standard.set(linkedStartEnabled, forKey: Self.linkedStartEnabledKey) }
    }
    /// 自动拾取开关持久化状态。与当前是否已取得前台运行槽分开保存。
    private(set) var autoPickEnabled = false
    /// 当前用于提示识别和投递输入的拾取键。
    private(set) var autoPickKey = "F"
    private(set) var gameAvailability = GameAvailability.notRunning
    private(set) var isAutoPicking = false
    /// 千音雅集占用当前任务槽时，页面可以直接停止演奏。
    private(set) var isMusicPlaying = false
    private(set) var interactionCount = 0
    private(set) var recognitionMilliseconds = 0
    /// 最近一次名称 OCR 耗时，命中同画面缓存时接近 0。
    private(set) var itemNameMilliseconds = 0
    private(set) var lastItemName = ""
    private(set) var lastPickDecision = ""
    var nameFilterEnabled = true {
        didSet { scheduleFilterSave() }
    }
    var pickFilterMode: PickNameFilter.Mode = .blacklist {
        didSet { scheduleFilterSave() }
    }
    var ignoredKeywords = "" {
        didSet { scheduleFilterSave() }
    }
    var blacklistExcludedNames = "" {
        didSet { scheduleFilterSave() }
    }
    /// 黑名单模式的模糊不拾取关键词，命中包含关系即跳过。
    var blacklistFuzzyNames = "" {
        didSet { scheduleFilterSave() }
    }
    var blacklistAllowedNames = "" {
        didSet { scheduleFilterSave() }
    }
    /// 是否启用黑名单模式的精确允许列表。
    var blacklistAllowedEnabled = false {
        didSet { scheduleFilterSave() }
    }
    var whitelistExcludedNames = "" {
        didSet { scheduleFilterSave() }
    }
    /// 是否启用白名单模式的不拾取列表。
    var whitelistExcludedEnabled = true {
        didSet { scheduleFilterSave() }
    }
    var whitelistAllowedNames = "" {
        didSet { scheduleFilterSave() }
    }
    var skipNonPickIcons = true {
        didSet { scheduleFilterSave() }
    }
    private var operation: Task<Void, Never>?
    @ObservationIgnored private var gameAvailabilityTask: Task<Void, Never>?
    @ObservationIgnored private var autoPickRestorePending = false
    /// 输入停止 300 ms 后落盘，避免连续按键触发大量磁盘写入。
    @ObservationIgnored private var filterSaveTask: Task<Void, Never>?
    private let recognizer = PickPromptRecognizer()
    private let itemNameRecognizer = ItemNameRecognizer()
    private let pickNameRules = Bundle.main.resourceURL.flatMap { try? PickNameRules(resources: $0) }
    var isBusy: Bool { operation != nil }

    /// 启动时在后台预热 Vision 中文模型，避免第一次识别等待模型加载。
    init() {
        let savedInterval = UserDefaults.standard.integer(forKey: Self.triggerIntervalKey)
        if (1...Int(Int32.max)).contains(savedInterval) { triggerInterval = savedInterval }
        linkedStartEnabled = UserDefaults.standard.bool(forKey: Self.linkedStartEnabledKey)
        let storedAutoPickEnabled = UserDefaults.standard.bool(forKey: Self.autoPickEnabledKey)
        autoPickEnabled = storedAutoPickEnabled
        autoPickRestorePending = storedAutoPickEnabled
        let storedPickKey = UserDefaults.standard.string(forKey: Self.autoPickKeyKey) ?? "F"
        autoPickKey = Self.autoPickKeys.contains(storedPickKey) ? storedPickKey : "F"
        loadGenshinInstallSettings()
        refreshDetectedGenshinInstallPath()
        if let settings = PickFilterSettings.load() {
            nameFilterEnabled = settings.nameFilterEnabled
            pickFilterMode = settings.mode
            skipNonPickIcons = settings.skipNonPickIcons
            blacklistAllowedEnabled = settings.blacklistAllowedEnabled
            whitelistExcludedEnabled = settings.whitelistExcludedEnabled
            ignoredKeywords = settings.ignoredKeywords
            blacklistExcludedNames = settings.blacklistExcludedNames
            blacklistFuzzyNames = settings.blacklistFuzzyNames
            blacklistAllowedNames = settings.blacklistAllowedNames
            whitelistExcludedNames = settings.whitelistExcludedNames
            whitelistAllowedNames = settings.whitelistAllowedNames
        }
        Task { await itemNameRecognizer.warmUp() }
        startGameAvailabilityMonitor()
    }

    func refreshPermissions() {
        hasGame = gameApplication != nil
        let captureStatus = CGPreflightScreenCaptureAccess() ? "已授权" : "待授权"
        let inputStatus = CGPreflightPostEventAccess() ? "已授权" : "待授权"
        status = "屏幕录制\(captureStatus) · 辅助功能\(inputStatus)"
    }

    func cancel() {
        operation?.cancel()
        maps.stopRecording()
        saveFilterSettings()
    }

    var gameAvailabilityText: String {
        switch gameAvailability {
        case .notRunning: return "原神未启动"
        case .windowUnavailable: return "等待可捕获窗口"
        case .ready: return "原神窗口正常"
        }
    }

    /// 更新用户选择的自动拾取运行状态。
    func setAutoPickEnabled(_ enabled: Bool) {
        autoPickEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.autoPickEnabledKey)
        guard enabled else {
            autoPickRestorePending = false
            if isAutoPicking { cancel() }
            return
        }
        autoPickRestorePending = true
        resumePersistedAutoPickIfReady()
    }

    /// 只接受自带模板支持的 F、E、G，并持久化到下次启动。
    func setAutoPickKey(_ key: String) {
        let normalized = key.uppercased()
        guard Self.autoPickKeys.contains(normalized) else { return }
        autoPickKey = normalized
        UserDefaults.standard.set(normalized, forKey: Self.autoPickKeyKey)
    }

    /// 保存可用的轮询间隔，保留自动拾取成功后的专用延时。
    func setTriggerInterval(_ milliseconds: Int) {
        triggerInterval = min(max(1, milliseconds), Int(Int32.max))
        UserDefaults.standard.set(triggerInterval, forKey: Self.triggerIntervalKey)
    }

    /// 使用系统模态文件选择器限定选择应用包，并保留到下次启动。
    func selectGenshinInstallPath() {
        let panel = NSOpenPanel()
        panel.title = "选择原神应用"
        panel.message = "请选择原神 .app 文件"
        panel.prompt = "选择"
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = true
        if !genshinInstallPath.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: genshinInstallPath).deletingLastPathComponent()
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard url.pathExtension.lowercased() == "app" else {
            status = "请选择原神 .app 文件。"
            return
        }
        customGenshinInstallPath = url.path
        genshinInstallMode = .custom
        saveGenshinInstallMode()
        status = "已选择原神应用：\(url.lastPathComponent)"
    }

    /// 当前用于显示和启动的应用路径，自动模式下始终采用最新检测结果。
    var genshinInstallPath: String {
        genshinInstallMode == .custom ? customGenshinInstallPath : detectedGenshinInstallPath
    }

    var genshinInstallStatusText: String {
        switch genshinInstallMode {
        case .automatic where !detectedGenshinInstallPath.isEmpty:
            return "已检测到原神 \(detectedGenshinInstallPath)"
        case .automatic:
            return "尚未检测到原神.app"
        case .custom where !customGenshinInstallPath.isEmpty:
            return "已选择 \(customGenshinInstallPath)"
        case .custom:
            return "尚未检测到原神.app"
        }
    }

    /// 自动模式检测成功时隐藏检测按钮，自定义或未检测到状态显示检测按钮。
    var showsGenshinDetectButton: Bool {
        genshinInstallMode == .custom || detectedGenshinInstallPath.isEmpty
    }

    /// 重新检测原神，并在失败时保留当前自定义路径。
    func detectGenshinInstallPath() {
        if let path = findGenshinApplication() {
            detectedGenshinInstallPath = path
            genshinInstallMode = .automatic
            saveGenshinInstallMode()
            dismissToast()
            status = "已检测到原神应用：\(URL(fileURLWithPath: path).lastPathComponent)"
            return
        }
        detectedGenshinInstallPath = ""
        showToast(Self.genshinDetectionWarningText)
    }

    /// 旧版曾直接保存自定义路径，升级时迁移为自定义模式以保留用户选择。
    private func loadGenshinInstallSettings() {
        let defaults = UserDefaults.standard
        if let rawMode = defaults.string(forKey: Self.genshinInstallModeKey),
           let mode = GenshinInstallMode(rawValue: rawMode) {
            genshinInstallMode = mode
            customGenshinInstallPath = defaults.string(forKey: Self.genshinCustomInstallPathKey) ?? ""
        } else if let legacyPath = defaults.string(forKey: Self.legacyGenshinInstallPathKey), !legacyPath.isEmpty {
            customGenshinInstallPath = legacyPath
            genshinInstallMode = .custom
            saveGenshinInstallMode()
        }
    }

    private func saveGenshinInstallMode() {
        let defaults = UserDefaults.standard
        defaults.set(genshinInstallMode.rawValue, forKey: Self.genshinInstallModeKey)
        defaults.set(customGenshinInstallPath, forKey: Self.genshinCustomInstallPathKey)
    }

    private func refreshDetectedGenshinInstallPath() {
        detectedGenshinInstallPath = findGenshinApplication() ?? ""
    }

    /// 优先扫描 PlayCover 的应用目录，再检查用户应用目录和系统应用目录。
    private func findGenshinApplication() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let directories = [
            home.appendingPathComponent("Applications/PlayCover", isDirectory: true),
            home.appendingPathComponent("Applications", isDirectory: true),
            URL(fileURLWithPath: "/Applications", isDirectory: true)
        ]
        for directory in directories {
            guard let applications = try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for application in applications.sorted(by: {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }) where application.pathExtension.lowercased() == "app" {
                guard let bundleIdentifier = Bundle(url: application)?.bundleIdentifier,
                      PlayCoverGame.gameBundleIDs.contains(bundleIdentifier) else { continue }
                return application.path
            }
        }
        return nil
    }

    /// 连接原神前台后启动单曲演奏，与自动拾取共用任务互斥和停止入口。
    func startMusicGame() {
        run { app in
            try self.requireScreenAccess()
            try self.requireInputAccess()
            self.isMusicPlaying = true
            defer { self.isMusicPlaying = false }
            let windowID = self.captureConnection?.window.id
            try await self.prepareInput(in: app)
            self.status = "正在等待千音雅集判定点…"
            try await AutoMusicGameTask.run(in: app, windowID: windowID) {
                self.status = "千音雅集演奏中。离开乐曲前请停止任务。"
            }
        }
    }

    private func startAutoPick(in app: NSRunningApplication) {
        run(in: app) { app in
            try self.requireScreenAccess()
            try self.requireInputAccess()
            self.isAutoPicking = true
            self.interactionCount = 0
            defer { self.isAutoPicking = false }
            var lastInput: ContinuousClock.Instant?
            while !app.isTerminated {
                try Task.checkCancellation()
                guard PlayCoverGame.isForeground(app) else {
                    self.status = "自动拾取已暂停，切回原神后继续。"
                    try await Task.sleep(for: .milliseconds(50))
                    continue
                }

                let preferredID = self.preferredGameWindowID
                let pickKey = self.autoPickKey
                let isCurrent: @MainActor () -> Bool = {
                    PlayCoverGame.isForeground(app) && self.preferredGameWindowID == preferredID && self.autoPickKey == pickKey
                }
                do {
                    var source = self.cachedGameCaptureSource(in: app)
                    if source == nil { source = try await self.refreshGameCaptureSource(in: app) }
                    try Task.checkCancellation()
                    guard isCurrent() else { continue }
                    guard let source else { throw PlayCoverGame.CaptureUnavailable() }

                    do {
                        try await PickFrameStream.run(source: source, isCurrent: isCurrent) { frame, canConsume in
                            lastInput = try await self.processAutoPickFrame(frame.image, displayedAt: frame.displayedAt,
                                                                            maxAge: .milliseconds(150), lastInput: lastInput,
                                                                            pickKey: pickKey, in: app, isCurrent: canConsume)
                        }
                    } catch is PickFrameStream.Unavailable {
                        self.gameCaptureSource = nil
                        lastInput = try await self.autoPickWithSnapshots(in: app, pickKey: pickKey,
                                                                        lastInput: lastInput, isCurrent: isCurrent)
                        // 下次开流重新读取窗口尺寸和过滤器。
                        self.gameCaptureSource = nil
                    }
                } catch let error as PickPromptRecognizer.UnsupportedFrameSize {
                    self.gameCaptureSource = nil
                    self.status = "\(error.localizedDescription) 正在重新查找原神窗口。"
                    try await Task.sleep(for: .milliseconds(100))
                } catch is PlayCoverGame.CaptureUnavailable {
                    self.gameCaptureSource = nil
                    self.status = "正在等待游戏画面。请还原原神窗口。"
                    try await Task.sleep(for: .milliseconds(250))
                }
            }
            self.hasGame = false
            self.status = "原神已退出，自动拾取已停止。"
        }
    }

    /// 截图流暂不可用时短暂沿用原轮询节拍，再重新建立持续取帧。
    private func autoPickWithSnapshots(in app: NSRunningApplication, pickKey: String,
                                       lastInput: ContinuousClock.Instant?,
                                       isCurrent: @MainActor () -> Bool) async throws -> ContinuousClock.Instant? {
        var lastInput = lastInput
        let deadline = ContinuousClock.now + .seconds(2)
        status = "连续取帧暂不可用，正在用单次截图复查。"
        repeat {
            try Task.checkCancellation()
            guard isCurrent() else { break }
            let started = ContinuousClock.now
            let image = try await captureGameFrame(in: app)
            let previous = lastInput
            lastInput = try await processAutoPickFrame(image, displayedAt: started, maxAge: .seconds(1),
                                                       lastInput: lastInput, pickKey: pickKey, in: app, isCurrent: isCurrent)
            let remaining = previous == lastInput ? .milliseconds(triggerInterval) - (ContinuousClock.now - started)
                : .milliseconds(10)
            let wait = min(remaining, deadline - ContinuousClock.now)
            if wait > .zero { try await Task.sleep(for: wait) }
        } while ContinuousClock.now < deadline
        return lastInput
    }

    /// 截图和流帧走同一套名单、拾取动画与发键检查。
    private func processAutoPickFrame(_ image: CGImage, displayedAt: ContinuousClock.Instant, maxAge: Duration,
                                      lastInput: ContinuousClock.Instant?, pickKey: String, in app: NSRunningApplication,
                                      isCurrent: @MainActor () -> Bool) async throws -> ContinuousClock.Instant? {
        try Task.checkCancellation()
        let sinceLastInput = lastInput.map { displayedAt - $0 }
        // 流可能在按键期间收到帧，松开后的 10 ms 内仍跳过这些画面。
        if let sinceLastInput, sinceLastInput < .milliseconds(10) { return lastInput }
        guard isCurrent(), ContinuousClock.now - displayedAt <= maxAge else { return lastInput }
        let match = try await detectPrompt(in: image, pickKey: pickKey, started: displayedAt)
        guard isCurrent(), ContinuousClock.now - displayedAt <= maxAge else { return lastInput }
        if PickFrameRunner.isSettling(match, sinceLastInput: sinceLastInput) {
            status = "拾取列表正在变化，等待下一帧。"
            return lastInput
        }
        guard match.detected else {
            status = "自动拾取运行中，等待 \(pickKey) 提示。"
            return lastInput
        }

        let decision = try await evaluatePick(match: match, in: image, pickKey: pickKey)
        guard isCurrent() else { return lastInput }
        guard decision.shouldPick else {
            status = decision.reason
            return lastInput
        }

        do {
            let sent = try await PickFrameRunner.run(prompt: match, sinceLastInput: sinceLastInput, isForeground: {
                isCurrent() && ContinuousClock.now - displayedAt <= maxAge
            }) {
                try await PlayCoverGame.tap(autoPickKeyCode, in: app, holdDuration: .milliseconds(10))
            }
            if sent {
                interactionCount += 1
                status = "自动拾取运行中，已发送 \(interactionCount) 次交互。"
                return .now
            }
            if isCurrent() { status = "本帧识别耗时较长，等待新画面。" }
        } catch {
            try Task.checkCancellation()
            if isCurrent() { throw error }
        }
        return lastInput
    }

    private var autoPickKeyCode: Int {
        switch autoPickKey {
        case "E": return kVK_ANSI_E
        case "G": return kVK_ANSI_G
        default: return kVK_ANSI_F
        }
    }

    /// 后台检测原神进程与窗口，避免任务启动后才迟到发现游戏不可用。
    private func startGameAvailabilityMonitor() {
        gameAvailabilityTask?.cancel()
        gameAvailabilityTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refreshGameAvailability()
                try? await Task.sleep(for: .milliseconds(750))
            }
        }
    }

    private func refreshGameAvailability() async {
        guard let app = PlayCoverGame.running else {
            hasGame = false
            gameAvailability = .notRunning
            gameCaptureSource = nil
            return
        }
        hasGame = true
        if isAutoPicking, cachedGameCaptureSource(in: app) != nil {
            gameAvailability = .ready
            return
        }
        do {
            let source = try await refreshGameCaptureSource(in: app)
            gameAvailability = source == nil ? .windowUnavailable : .ready
        } catch {
            gameCaptureSource = nil
            gameAvailability = .windowUnavailable
        }
        resumePersistedAutoPickIfReady()
    }

    private func resumePersistedAutoPickIfReady() {
        guard autoPickEnabled, autoPickRestorePending,
              gameAvailability == .ready, !isAutoPicking, operation == nil,
              let app = PlayCoverGame.running else { return }
        autoPickRestorePending = false
        startAutoPick(in: app)
    }

    /// 自动查找并连接原神主窗口。
    func startCapture() {
        guard !captureStarted, !isBusy else { return }
        if let app = PlayCoverGame.running {
            connectCapture(in: app)
            return
        }
        guard linkedStartEnabled,
              let applicationURL = selectedGenshinApplicationURL else {
            hasGame = false
            showCaptureStartWarning()
            return
        }
        launchGenshinAndStartCapture(at: applicationURL)
    }

    private func connectCapture(in app: NSRunningApplication) {
        run(in: app) { app in
            try self.requireScreenAccess()
            let source = try await PlayCoverGame.findWindow(processID: app.processIdentifier)
            try Task.checkCancellation()
            guard let source, !app.isTerminated else {
                self.hasGame = !app.isTerminated
                self.showCaptureStartWarning()
                return
            }
            try await self.connectCapture(to: source, app: app)
        }
    }

    /// 启动所选应用后等待进程和可捕获窗口，再完成截图器连接。
    private func launchGenshinAndStartCapture(at applicationURL: URL) {
        guard operation == nil else { return }
        hasGame = false
        status = "正在启动原神…"
        operation = Task {
            do {
                try await PlayCoverGame.launch(at: applicationURL)
                let app = try await PlayCoverGame.waitForRunning()
                self.hasGame = true
                self.status = "原神已启动，正在等待游戏窗口…"
                try self.requireScreenAccess()
                let source = try await self.waitForCaptureWindow(processID: app.processIdentifier)
                try await self.connectCapture(to: source, app: app)
            } catch is CancellationError {
                status = "操作已取消。"
            } catch {
                status = error.localizedDescription
            }
            await recognizer.close()
            operation = nil
        }
    }

    private var selectedGenshinApplicationURL: URL? {
        guard !genshinInstallPath.isEmpty else { return nil }
        let url = URL(fileURLWithPath: genshinInstallPath)
        guard url.pathExtension.lowercased() == "app",
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// 启动后游戏窗口可能比进程更晚出现，最多等待 30 秒。
    private func waitForCaptureWindow(processID: pid_t) async throws -> PlayCoverGame.WindowSource {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(30)
        var lastError: (any Error)?
        while clock.now < deadline {
            try Task.checkCancellation()
            do {
                if let source = try await PlayCoverGame.findWindow(processID: processID) { return source }
            } catch {
                lastError = error
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        if let lastError { throw lastError }
        throw PlayCoverGame.failure("已启动原神，但未检测到可捕获的游戏窗口。请还原游戏窗口后重试。")
    }

    /// 每次启动失败都重新开始 Toast 的显示时间。
    private func showCaptureStartWarning() {
        showToast(Self.captureStartWarningText)
    }

    private func showToast(_ message: String) {
        status = message
        toast = Toast(message: message)
    }

    func dismissToast() { toast = nil }

    /// 向主窗口展示简短提示，供仅完成界面、尚未接入后端能力的入口反馈状态。
    func presentMessage(_ message: String) {
        showToast(message)
    }

    /// 手动选窗按窗口 ID 验证并连接，即使自动找窗未通过尺寸或应用匹配也可使用。
    func startCapture(in target: PlayCoverGame.WindowTarget) async throws {
        try requireScreenAccess()
        guard let app = NSRunningApplication(processIdentifier: target.processID),
              let source = try await PlayCoverGame.findWindow(processID: target.processID, windowID: target.id) else {
            throw PlayCoverGame.failure("所选窗口已不可用，请还原窗口或重新选择。")
        }
        try await connectCapture(to: source, app: app, manual: true)
    }

    /// 先验证目标能输出画面，再更新运行状态和后续任务共用的目标。
    private func connectCapture(to source: PlayCoverGame.WindowSource, app: NSRunningApplication,
                                manual: Bool = false) async throws {
        try Task.checkCancellation()
        let image = try await source.screenshot()
        try Task.checkCancellation()
        guard !app.isTerminated else { throw PlayCoverGame.failure("所选窗口的应用已退出。") }
        if manual, isBusy || captureStarted {
            throw PlayCoverGame.failure("请先停止当前截图器或任务，再连接所选窗口。")
        }
        captureConnection = (source.target, app)
        dismissToast()
        hasGame = true
        frame = image
        let name = source.target.title.isEmpty ? source.target.applicationName : source.target.title
        status = "已连接「\(name)」，捕获尺寸 \(image.width) × \(image.height)。"
    }

    /// 停止当前任务并解除截图器绑定。
    func stopCapture() {
        cancel()
        dismissToast()
        captureConnection = nil
        hasGame = PlayCoverGame.running != nil
        status = "截图器已停止。"
    }

    func testMapKey() {
        run { app in
            try self.requireInputAccess()
            try await self.prepareInput(in: app)
            try await PlayCoverGame.tap(kVK_ANSI_M, in: app)
            self.status = "已向游戏发送 M。请确认地图是否打开或关闭。"
        }
    }

    func inspectPrompt() {
        run { app in
            try self.requireScreenAccess()
            let match = try await self.capturePrompt(in: app)
            let score = match.score.formatted(.percent.precision(.fractionLength(0)))
            guard match.detected else {
                self.status = "未识别到 \(self.autoPickKey) 提示（最高匹配度 \(score)）。"
                return
            }
            if let decision = self.nameFilter.decisionWithoutName(isExcludedIcon: match.isExcludedIcon), !decision.shouldPick {
                self.lastItemName = ""
                self.lastPickDecision = decision.reason
                self.status = "识别到 \(self.autoPickKey)（匹配度 \(score)）。\(decision.reason)"
                return
            }
            let name = try await self.readItemName(match: match, in: self.frame, pickKey: self.autoPickKey)
            let decision = self.nameFilter.decide(name, isExcludedIcon: match.isExcludedIcon)
            self.lastPickDecision = decision.reason
            self.status = "识别到 \(self.autoPickKey)（匹配度 \(score)），物品名称：\(name ?? "未识别")。\(decision.reason)"
        }
    }

    func pickOnce() {
        run { app in
            try self.requireScreenAccess()
            try self.requireInputAccess()
            try await self.prepareInput(in: app)
            let match = try await self.capturePrompt(in: app)
            guard match.detected else {
                self.status = "未发现 \(self.autoPickKey) 提示（最高匹配度 \(match.score.formatted(.percent.precision(.fractionLength(0))))）。"
                return
            }
            let decision = try await self.evaluatePick(match: match, in: self.frame, pickKey: self.autoPickKey)
            guard decision.shouldPick else {
                self.status = decision.reason
                return
            }

            try await PlayCoverGame.tap(self.autoPickKeyCode, in: app)
            self.status = "已发送 \(self.autoPickKey)，正在复查提示…"
            try await Task.sleep(for: .milliseconds(250))
            let remaining = try await self.capturePrompt(in: app)
            self.status = remaining.detected
                ? "已发送 \(self.autoPickKey)，画面仍有 \(self.autoPickKey) 提示。"
                : "已发送 \(self.autoPickKey)，当前画面未再识别到 \(self.autoPickKey) 提示。"
        }
    }

    /// 地图页、调度器和脚本共用原有的单任务槽和取消入口。
    func startRoute(_ route: MapRoute) {
        let options = maps.options
        do {
            try MapRouteActions.validate(route, options: options)
        } catch {
            status = error.localizedDescription
            return
        }
        run { app in
            let game = try await self.prepareMapGame(app)
            try await self.executeRoute(route, options: options, game: game)
        }
    }

    /// 在一次任务内按调度器顺序执行路线和调用路线的 JavaScript。
    func startMapGroup(_ group: MapDispatchGroup, from entryID: UUID? = nil) {
        let offset = entryID.flatMap { id in group.entries.firstIndex { $0.id == id } } ?? 0
        let entries = group.entries.dropFirst(offset).filter(\.enabled)
        guard !entries.isEmpty else {
            status = "配置组没有启用的任务。"
            return
        }
        let options = maps.options
        run { app in
            let game = try await self.prepareMapGame(app)
            for entry in entries {
                try Task.checkCancellation()
                let url = entry.kind == .script
                    ? URL(fileURLWithPath: entry.file)
                    : try MapRouteLibrary.resolve(entry.file, under: MapRouteLibrary.routes)
                for iteration in 1...min(max(entry.repeats, 1), 99) {
                    self.status = "\(group.name) · \(url.lastPathComponent) · 第 \(iteration) 次"
                    switch entry.kind {
                    case .route:
                        try await self.executeRoute(MapRouteLibrary.read(url), options: options, game: game)
                    case .script:
                        try await self.executeMapScript(url, options: options, game: game)
                    }
                }
            }
            self.status = "配置组「\(group.name)」已完成。"
        }
    }

    func startMapScript(_ url: URL) {
        let options = maps.options
        run { app in
            let game = try await self.prepareMapGame(app)
            try await self.executeMapScript(url, options: options, game: game)
            self.status = "地图脚本「\(url.lastPathComponent)」已完成。"
        }
    }

    private func executeMapScript(_ url: URL, options: MapRouteOptions, game: MapGameSession) async throws {
        let gameAPI = MapScriptGameAPI(game: game)
        do {
            try await MapScriptProcess.run(url, gameAPI: gameAPI) { route in
                try await self.executeRoute(route, options: options, game: game)
            } status: { message in
                self.status = message
            }
            await gameAPI.close()
        } catch {
            await gameAPI.close()
            throw error
        }
    }

    /// 定位或录制路径点。只读取游戏截图，由用户决定何时采点。
    func locateRoutePoint(append: Bool) {
        guard let scene = MapRouteScene(rawValue: maps.route.mapName) else {
            status = "当前路线使用未知的地图。"
            return
        }
        let method = maps.route.matchingMethod
        run { app in
            let windowID = self.captureConnection?.window.id
            try self.requireScreenAccess()
            try await self.prepareInput(in: app)
            let game = try await MapGameSession(app: app, windowID: windowID)
            let worker = MapRecognitionWorker(scene: scene, method: method)
            do {
                self.status = "正在定位小地图…"
                let image = try await game.capture()
                let position = try await worker.recognize(MapPlayerPosition?.self, command: .locate, image: image)
                await worker.close()
                guard let position else { throw MapRouteError("未识别到位置。请确认地图场景与小地图方向设置。") }
                self.maps.record(position, append: append)
                let coordinates = "\(position.x.formatted(.number.precision(.fractionLength(1)))), \(position.y.formatted(.number.precision(.fractionLength(1))))"
                self.status = append ? "已记录路径点 \(coordinates)。" : "当前位置 \(coordinates)。"
            } catch {
                await worker.close()
                throw error
            }
        }
    }

    func beginRouteRecording() {
        guard !maps.isRecording else { return }
        maps.beginRecording { [weak self] in
            guard let self, self.maps.isRecording,
                  let app = self.gameApplication, PlayCoverGame.isForeground(app) else { return }
            self.locateRoutePoint(append: true)
        }
        locateRoutePoint(append: true)
    }

    func stopRouteRecording() {
        guard maps.isRecording else { return }
        maps.stopRecording()
        operation?.cancel()
    }

    func showMapError(_ error: any Error) { status = error.localizedDescription }

    private func prepareMapGame(_ app: NSRunningApplication) async throws -> MapGameSession {
        let windowID = captureConnection?.window.id
        try requireScreenAccess()
        try requireInputAccess()
        try await prepareInput(in: app)
        return try await MapGameSession(app: app, windowID: windowID)
    }

    private func executeRoute(_ route: MapRoute, options: MapRouteOptions, game: MapGameSession) async throws {
        guard let scene = MapRouteScene(rawValue: route.mapName) else {
            throw MapRouteError("未知地图：\(route.mapName)。")
        }
        guard ["TemplateMatch", "SIFT"].contains(route.matchingMethod) else {
            throw MapRouteError("未知地图匹配方式：\(route.matchingMethod)。")
        }
        if try maps.coolingDown(route, options: options) {
            status = "已跳过冷却中的路线「\(route.name)」。"
            return
        }
        let retries = min(max(options.retryCount, 0), 5)
        var attempt = 0
        var recovered = false
        while true {
            let executor = MapRouteExecutor(game: game, scene: scene, method: route.matchingMethod, options: options) {
                self.status = $0
            } pick: { image in
                try Task.checkCancellation()
                self.frame = image
                let prompt = try await self.recognizer.detect(in: image, pickKey: self.autoPickKey)
                guard prompt.detected, !prompt.isTransitioning else { return false }
                let decision = try await self.evaluatePick(match: prompt, in: image, pickKey: self.autoPickKey)
                if decision.shouldPick { try await game.key(kVK_ANSI_F, .milliseconds(10)) }
                return decision.shouldPick
            }
            do {
                try await executor.run(route)
            } catch is CancellationError {
                throw CancellationError()
            } catch is MapRouteRecovered where !recovered && route.points.first?.type == "teleport" {
                recovered = true
                status = "回血后从首个传送点重试「\(route.name)」。"
                continue
            } catch {
                if attempt == retries {
                    try maps.appendRun(route, account: options.account, succeeded: false, detail: error.localizedDescription)
                    throw error
                }
                attempt += 1
                status = "正在重试路线「\(route.name)」，第 \(attempt) 次。"
                try await Task.sleep(for: .milliseconds(700))
                continue
            }
            try maps.appendRun(route, account: options.account, succeeded: true, detail: "路线已完成。")
            status = "路线「\(route.name)」已完成。"
            return
        }
    }

    private func prepareInput(in app: NSRunningApplication) async throws {
        status = "等待原神切到前台。如果没有自动切换，请在 10 秒内点一下游戏窗口。"
        try await PlayCoverGame.waitForForeground(app)
    }

    private var nameFilter: PickNameFilter {
        let isBlacklist = pickFilterMode == .blacklist
        return PickNameFilter(enabled: nameFilterEnabled, mode: pickFilterMode, rules: pickNameRules,
                              skipNonPickIcons: skipNonPickIcons, ignoredKeywords: isBlacklist ? ignoredKeywords : "",
                              excludedNames: isBlacklist
                                  ? blacklistExcludedNames
                                  : (whitelistExcludedEnabled ? whitelistExcludedNames : ""),
                              fuzzyExcludedNames: isBlacklist ? blacklistFuzzyNames : "",
                              allowedNames: isBlacklist
                                  ? (blacklistAllowedEnabled ? blacklistAllowedNames : "")
                                  : whitelistAllowedNames)
    }

    /// 将当前过滤设置写入 JSON；窗口关闭或停止任务时也会立即落盘。
    private func saveFilterSettings() {
        PickFilterSettings(nameFilterEnabled: nameFilterEnabled, mode: pickFilterMode,
                           skipNonPickIcons: skipNonPickIcons,
                           blacklistAllowedEnabled: blacklistAllowedEnabled,
                           whitelistExcludedEnabled: whitelistExcludedEnabled,
                           ignoredKeywords: ignoredKeywords,
                           blacklistExcludedNames: blacklistExcludedNames,
                           blacklistFuzzyNames: blacklistFuzzyNames,
                           blacklistAllowedNames: blacklistAllowedNames,
                           whitelistExcludedNames: whitelistExcludedNames,
                           whitelistAllowedNames: whitelistAllowedNames).save()
    }

    /// 输入过程中延迟保存，避免每敲一个字都写磁盘。
    private func scheduleFilterSave() {
        filterSaveTask?.cancel()
        filterSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.saveFilterSettings()
        }
    }

    private func readItemName(match: PickPrompt, in image: CGImage?, pickKey: String) async throws -> String? {
        guard let image else { return nil }
        let started = ContinuousClock.now
        let result = try await itemNameRecognizer.recognize(in: image, prompt: match,
                                                            paddle: recognizer, pickKey: pickKey)
        try Task.checkCancellation()
        let elapsed = ContinuousClock.now - started
        itemNameMilliseconds = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
        let name = result.text.isEmpty ? nil : result.text
        lastItemName = name ?? ""
        return name
    }

    private func evaluatePick(match: PickPrompt, in image: CGImage?, pickKey: String) async throws -> PickDecision {
        let filter = nameFilter
        if let decision = filter.decisionWithoutName(isExcludedIcon: match.isExcludedIcon) {
            lastItemName = ""
            lastPickDecision = decision.reason
            return decision
        }
        let name = try await readItemName(match: match, in: image, pickKey: pickKey)
        let decision = nameFilter.decide(name, isExcludedIcon: match.isExcludedIcon)
        lastPickDecision = decision.reason
        return decision
    }

    private func capturePrompt(in app: NSRunningApplication) async throws -> PickPrompt {
        try Task.checkCancellation()
        let started = ContinuousClock.now
        let image = try await captureGameFrame(in: app)
        try Task.checkCancellation()
        frame = image
        return try await detectPrompt(in: image, pickKey: autoPickKey, started: started)
    }

    /// 持续取帧时直接使用回调交付的像素，不让预览持有流的缓冲区。
    private func detectPrompt(in image: CGImage, pickKey: String,
                              started: ContinuousClock.Instant) async throws -> PickPrompt {
        let match: PickPrompt
        do {
            match = try await recognizer.detect(in: image, pickKey: pickKey)
        } catch let error as PickPromptRecognizer.UnsupportedFrameSize {
            gameCaptureSource = nil
            throw error
        }
        try Task.checkCancellation()
        let elapsed = ContinuousClock.now - started
        recognitionMilliseconds = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
        return match
    }

    /// 优先复用监控缓存，截图失败时只重新解析一次窗口。
    private func captureGameFrame(in app: NSRunningApplication) async throws -> CGImage {
        if let source = cachedGameCaptureSource(in: app) {
            do {
                return try await PlayCoverGame.capture(source: source)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                gameCaptureSource = nil
            }
        }
        guard let source = try await refreshGameCaptureSource(in: app) else {
            throw PlayCoverGame.CaptureUnavailable()
        }
        return try await PlayCoverGame.capture(source: source)
    }

    /// 普通窗口仍可手动连接。拾取只参考同一原神进程的窗口。
    private var preferredGameWindowID: CGWindowID? {
        guard let window = captureConnection?.window, window.isGame else { return nil }
        return window.id
    }

    /// 窗口偏好和所属进程未变化时，回退到的主窗口也可以复用。
    private func cachedGameCaptureSource(in app: NSRunningApplication) -> PlayCoverGame.WindowSource? {
        guard let cached = gameCaptureSource, cached.preferredID == preferredGameWindowID,
              cached.window.target.processID == app.processIdentifier else { return nil }
        return cached.window
    }

    /// 用户选中的窗口暂时缩小或不可见时，在同一进程查找可识别的主窗口。
    private func refreshGameCaptureSource(in app: NSRunningApplication) async throws -> PlayCoverGame.WindowSource? {
        let preferredID = preferredGameWindowID
        let source = try await PlayCoverGame.findWindow(processID: app.processIdentifier, preferredGameWindowID: preferredID)
        guard preferredID == preferredGameWindowID else { return nil }
        gameCaptureSource = source.map { (window: $0, preferredID: preferredID) }
        return source
    }

    /// 已连接时使用所选应用；连接的应用退出后由用户停止并重新选窗。
    private var gameApplication: NSRunningApplication? {
        if let captureConnection { return captureConnection.app.isTerminated ? nil : captureConnection.app }
        return PlayCoverGame.running
    }

    private func run(_ action: @escaping @MainActor (NSRunningApplication) async throws -> Void) {
        guard operation == nil else { return }
        guard let app = gameApplication else {
            hasGame = false
            status = captureStarted ? "所选应用已退出，请停止截图器并重新连接。"
                : "请先用 PlayCover 启动原神，再试一次。"
            return
        }
        run(in: app, action)
    }

    /// 共享已经定位到目标应用的任务生命周期与取消入口。
    private func run(in app: NSRunningApplication, _ action: @escaping @MainActor (NSRunningApplication) async throws -> Void) {
        hasGame = true
        status = "正在处理…"
        operation = Task {
            do {
                try await action(app)
            } catch is CancellationError {
                status = "操作已取消。"
            } catch {
                status = error.localizedDescription
            }
            await recognizer.close()
            operation = nil
        }
    }

    private func requireScreenAccess() throws {
        try PlayCoverGame.requireScreenAccess()
    }

    private func requireInputAccess() throws {
        guard CGPreflightPostEventAccess() || CGRequestPostEventAccess() else {
            throw PlayCoverGame.failure("请在「隐私与安全性 → 辅助功能」授权 BetterFI，再试一次。")
        }
    }
}
