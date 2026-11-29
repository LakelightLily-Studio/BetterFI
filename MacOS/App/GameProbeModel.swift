import AppKit
import Carbon.HIToolbox
import Observation
import os
import UniformTypeIdentifiers

/// 管理截图、独立任务和共用取帧的前台实时触发器。
@MainActor
@Observable
final class GameProbeModel {
    private static let pickLogger = Logger(subsystem: "io.bettergi.mac.prototype", category: "AutoPick")

    private struct PickFrameRecognition {
        let prompt: PickPrompt
        let started: ContinuousClock.Instant
        let finished: ContinuousClock.Instant
        let transitionAge: Duration?
    }

    private struct PickNameObservation {
        let key: ItemNameRecognizer.CacheKey
        let result: ItemNameResult
        let finishedAt: ContinuousClock.Instant
    }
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
    let storySettings = AutoStorySettings()
    let storyAudio = AutoStoryAudio()
    let musicAlbumSettings = MusicAlbumSettings()
    let storyShortcuts = AutoStoryShortcuts()
    let quickTeleportSettings = QuickTeleportSettings()
    let mapMask = MapMaskModel()
    let skillCooldownSettings = SkillCooldownSettings()
    let autoEatSettings = AutoEatSettings()
    @ObservationIgnored private lazy var skillCooldownOverlay = SkillCooldownOverlay(settings: skillCooldownSettings)
    @ObservationIgnored private var skillCooldownTrigger: SkillCooldownTrigger?
    @ObservationIgnored private lazy var mapMaskOverlay = MapMaskOverlay(model: mapMask)
    @ObservationIgnored private var realtimeTask: Task<Void, Never>?
    private var storyRunRequested = false
    private var quickTeleportRunRequested = false
    private var mapMaskRunRequested = false
    private var skillCooldownRunRequested = false
    private var autoEatRunRequested = false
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
    /// 自动拾取开启时使用的持续取帧上限。识别链路忙时会丢弃中间帧，只保留最新画面。
    private(set) var pickFrameRate = 60
    @ObservationIgnored private var pickFrameRateRevision = 0
    private static let pickFrameRateKey = "AutoPickCaptureFrameRate"
    static let supportedPickFrameRates = [60, 120]
    private(set) var pickOCREngine = PickOCREngine.automatic
    private static let pickOCREngineKey = "AutoPickOCREngine"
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
    private(set) var musicMode: MusicAlbumTask.Mode?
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
    @ObservationIgnored private var cachedNameFilter: PickNameFilter?
    /// 当前连续过渡的起始时间，限制动态背景造成的长时间暂停。
    @ObservationIgnored private var pickTransitionSince: ContinuousClock.Instant?
    @ObservationIgnored private var pickNameFallback = PickFrameRunner.NameFallback()
    @ObservationIgnored private var pickNameBackgroundTask: Task<Void, Never>?
    @ObservationIgnored private var pickNameObservation: PickNameObservation?
    /// 列表没有提示但出现滚动图标时的节流时间。
    @ObservationIgnored private var lastPickScroll: ContinuousClock.Instant?
    private let recognizer = PickPromptRecognizer()
    private let itemNameRecognizer = ItemNameRecognizer()
    private let pickNameRules = Bundle.main.resourceURL.flatMap { try? PickNameRules(resources: $0) }
    var isBusy: Bool { operation != nil || isAutoPicking }
    var canStartCapture: Bool { !captureStarted && operation == nil }
    var canStopTask: Bool { isBusy || maps.isRecording || hasRealtimeTriggers }
    /// 实时触发可以暂停，只有其他独立任务或路线录制会阻止演奏启动。
    var musicStartBlockReason: String? {
        if maps.isRecording { return "请先停止路线录制。" }
        if operation != nil { return "请等待当前任务结束。" }
        return nil
    }
    var gameWindowIsForeground: Bool {
        guard operation == nil, !maps.isRecording, realtimeTask != nil || captureStarted,
              captureConnection?.window.isGame != false,
              let app = realtimeApplication else { return false }
        return PlayCoverGame.isForeground(app)
    }

    private var storyActive: Bool {
        guard storySettings.enabled(.enabled) else { return false }
        if let target = captureConnection { return storyRunRequested && target.window.isGame }
        return storyRunRequested || isAutoPicking
    }

    private var quickTeleportActive: Bool {
        quickTeleportRunRequested && quickTeleportSettings.enabled && captureConnection?.window.isGame != false
    }

    private var quickTeleportCanInput: Bool {
        quickTeleportActive && (!quickTeleportSettings.requiresHeldShortcut || storyShortcuts.isTeleportShortcutHeld)
    }

    private var mapMaskActive: Bool {
        mapMaskRunRequested && mapMask.enabled && captureConnection?.window.isGame != false
    }

    private var skillCooldownActive: Bool {
        skillCooldownRunRequested && skillCooldownSettings.enabled && captureConnection?.window.isGame != false
    }

    private var autoEatActive: Bool {
        autoEatRunRequested && autoEatSettings.enabled && captureConnection?.window.isGame != false
    }

    private var hasRealtimeTriggers: Bool {
        isAutoPicking || storyActive || quickTeleportActive || mapMaskActive || skillCooldownActive || autoEatActive
    }

    /// 启动时在后台预热 Vision 中文模型，避免第一次识别等待模型加载。
    init() {
        let savedInterval = UserDefaults.standard.integer(forKey: Self.triggerIntervalKey)
        if (1...Int(Int32.max)).contains(savedInterval) { triggerInterval = savedInterval }
        let savedPickFrameRate = UserDefaults.standard.integer(forKey: Self.pickFrameRateKey)
        if Self.supportedPickFrameRates.contains(savedPickFrameRate) { pickFrameRate = savedPickFrameRate }
        if let savedEngine = UserDefaults.standard.string(forKey: Self.pickOCREngineKey),
           let engine = PickOCREngine(rawValue: savedEngine) { pickOCREngine = engine }
        linkedStartEnabled = UserDefaults.standard.bool(forKey: Self.linkedStartEnabledKey)
        quickTeleportRunRequested = quickTeleportSettings.enabled
        mapMaskRunRequested = mapMask.enabled
        skillCooldownRunRequested = skillCooldownSettings.enabled
        autoEatRunRequested = autoEatSettings.enabled
        if mapMaskRunRequested { mapMask.loadIfNeeded() }
        let storedAutoPickEnabled = UserDefaults.standard.bool(forKey: Self.autoPickEnabledKey)
        autoPickEnabled = storedAutoPickEnabled
        autoPickRestorePending = storedAutoPickEnabled
        let storedPickKey = UserDefaults.standard.string(forKey: Self.autoPickKeyKey) ?? "F"
        autoPickKey = Self.autoPickKeys.contains(storedPickKey) ? storedPickKey : "F"
        if storedAutoPickEnabled {
            let pickKey = autoPickKey
            Task { await recognizer.warmUp(pickKey: pickKey) }
        }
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
        storyShortcuts.attach(to: self)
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
        realtimeTask?.cancel()
        storyRunRequested = false
        quickTeleportRunRequested = false
        mapMaskRunRequested = false
        skillCooldownRunRequested = false
        autoEatRunRequested = false
        skillCooldownTrigger?.reset(discardCooldowns: true)
        mapMaskOverlay.hide()
        autoPickRestorePending = false
        pickTransitionSince = nil
        pickNameFallback = .init()
        pickNameBackgroundTask?.cancel()
        pickNameObservation = nil
        lastPickScroll = nil
        maps.stopRecording()
        updateStoryAudio()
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
            isAutoPicking = false
            pickTransitionSince = nil
            pickNameFallback = .init()
            pickNameBackgroundTask?.cancel()
            pickNameObservation = nil
            lastPickScroll = nil
            if !hasRealtimeTriggers { realtimeTask?.cancel() }
            return
        }
        autoPickRestorePending = true
        Task { await recognizer.warmUp(pickKey: autoPickKey) }
        resumeRealtimeIfReady()
    }

    /// 设置页和快捷键共用同一配置与触发入口。
    func setStorySetting(_ key: AutoStorySettings.Key, value: String) {
        storySettings[key] = value
        if key == .enabled {
            storyRunRequested = value == "true"
            if !hasRealtimeTriggers { realtimeTask?.cancel() }
            resumeRealtimeIfReady()
        }
        if [.enabled, .diagnostics, .waitForVoice, .voiceTimeout].contains(key) { updateStoryAudio() }
    }

    func setQuickTeleportEnabled(_ enabled: Bool) {
        quickTeleportSettings.setEnabled(enabled)
        quickTeleportRunRequested = enabled
        if !hasRealtimeTriggers { realtimeTask?.cancel() }
        resumeRealtimeIfReady()
    }

    func setQuickTeleportRequiresHeldShortcut(_ enabled: Bool) {
        quickTeleportSettings.requiresHeldShortcut = enabled
        if enabled, storyShortcuts.label(for: .quickTeleportHold) == "未设置" {
            presentMessage("请在「快捷键」设置快速传送的按住键。")
        }
    }

    func setMapMaskEnabled(_ enabled: Bool) {
        mapMask.enabled = enabled
        mapMaskRunRequested = enabled
        if enabled {
            mapMask.loadIfNeeded()
        } else {
            mapMaskOverlay.hide()
            if !hasRealtimeTriggers { realtimeTask?.cancel() }
        }
        resumeRealtimeIfReady()
    }

    func setSkillCooldownEnabled(_ enabled: Bool) {
        skillCooldownSettings.setEnabled(enabled)
        skillCooldownRunRequested = enabled
        if !enabled {
            skillCooldownTrigger?.reset(discardCooldowns: true)
            if !hasRealtimeTriggers { realtimeTask?.cancel() }
        }
        resumeRealtimeIfReady()
    }

    /// 自动吃药与其他实时触发共用截图流，关闭后立即停止其按键。
    func setAutoEatEnabled(_ enabled: Bool) {
        autoEatSettings.setEnabled(enabled)
        autoEatRunRequested = enabled
        if !hasRealtimeTriggers { realtimeTask?.cancel() }
        resumeRealtimeIfReady()
    }

    /// 只接受自带模板支持的 F、E、G，并持久化到下次启动。
    func setAutoPickKey(_ key: String) {
        let normalized = key.uppercased()
        guard Self.autoPickKeys.contains(normalized) else { return }
        autoPickKey = normalized
        UserDefaults.standard.set(normalized, forKey: Self.autoPickKeyKey)
        if autoPickEnabled {
            Task { await recognizer.warmUp(pickKey: normalized) }
        }
    }

    /// 保存可用的轮询间隔，保留自动拾取成功后的专用延时。
    func setTriggerInterval(_ milliseconds: Int) {
        triggerInterval = min(max(1, milliseconds), Int(Int32.max))
        UserDefaults.standard.set(triggerInterval, forKey: Self.triggerIntervalKey)
    }

    /// 保存取帧上限，并让运行中的捕获流重新读取设置。
    func setPickFrameRate(_ framesPerSecond: Int) {
        guard framesPerSecond != pickFrameRate,
              Self.supportedPickFrameRates.contains(framesPerSecond) else { return }
        pickFrameRate = framesPerSecond
        pickFrameRateRevision &+= 1
        UserDefaults.standard.set(framesPerSecond, forKey: Self.pickFrameRateKey)
    }

    /// 新画面使用所选引擎，结束上一种方式的 Vision 补判。
    func setPickOCREngine(_ engine: PickOCREngine) {
        guard pickOCREngine != engine else { return }
        pickOCREngine = engine
        UserDefaults.standard.set(engine.rawValue, forKey: Self.pickOCREngineKey)
        pickNameFallback = .init()
        pickNameBackgroundTask?.cancel()
        pickNameObservation = nil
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

    /// 单曲与专辑临时接管实时触发的窗口，演奏结束后恢复实时触发。
    func startMusicGame(_ mode: MusicAlbumTask.Mode) {
        guard musicStartBlockReason == nil else { return }
        guard captureConnection?.window.isGame != false else {
            showToast("请在截图器中选择原神窗口，再启动自动千音雅集。")
            return
        }
        guard let app = gameApplication else {
            hasGame = false
            showToast(captureStarted ? "所选原神窗口已退出，请重新连接截图器。" : "请先启动原神，再开始自动演奏。")
            return
        }
        let windowID = captureConnection?.window.id
        let difficulty = musicAlbumSettings.difficulty
        let mustCanorus = musicAlbumSettings.mustCanorus
        dismissToast()
        run(in: app, allowWhilePicking: true, music: mode) { app in
            try self.requireScreenAccess()
            try self.requireInputAccess()
            try await self.prepareInput(in: app)
            try await MusicAlbumTask.run(mode, in: app, windowID: windowID, difficulty: difficulty, mustCanorus: mustCanorus) {
                self.status = $0
            }
        }
    }

    /// 仅停止对应的演奏，保留其他实时触发的运行请求。
    func stopMusicGame(_ mode: MusicAlbumTask.Mode) {
        guard musicMode == mode else { return }
        operation?.cancel()
    }

    /// 实时触发共用一条窗口流，地图传送和剧情可以独占当前画面。
    private func startRealtime(in app: NSRunningApplication) {
        let story = AutoStoryTrigger(settings: storySettings, audio: storyAudio)
        let quickTeleport = QuickTeleportTrigger(settings: quickTeleportSettings)
        let mapMaskTrigger = MapMaskTrigger(model: mapMask, overlay: mapMaskOverlay)
        let skillCooldown = SkillCooldownTrigger(settings: skillCooldownSettings, overlay: skillCooldownOverlay)
        let autoEat = AutoEatTrigger()
        skillCooldownTrigger = skillCooldown
        isAutoPicking = autoPickEnabled && autoPickRestorePending
        autoPickRestorePending = false
        interactionCount = 0
        realtimeTask = Task {
            do {
                try requireScreenAccess()
                if isAutoPicking || storyActive || quickTeleportActive || autoEatActive { try requireInputAccess() }
                try await runRealtime(in: app, story: story, quickTeleport: quickTeleport,
                                      mapMask: mapMaskTrigger, skillCooldown: skillCooldown, autoEat: autoEat)
            } catch is CancellationError {
                // 停止截图或进入独立任务时保留调用方设置的状态。
            } catch {
                if !app.isTerminated {
                    status = error.localizedDescription
                    storyRunRequested = false
                    quickTeleportRunRequested = false
                    mapMaskRunRequested = false
                    skillCooldownRunRequested = false
                    autoEatRunRequested = false
                }
            }
            await story.close()
            await quickTeleport.close()
            await mapMaskTrigger.close()
            await skillCooldown.close()
            skillCooldownTrigger = nil
            await recognizer.close()
            if app.isTerminated, !Task.isCancelled {
                // PlayCover 应用分辨率设置时会重启游戏。保留用户开关，待监视器连接新进程。
                autoPickRestorePending = autoPickRestorePending || (autoPickEnabled && isAutoPicking)
                if gameCaptureSource?.window.target.processID == app.processIdentifier { gameCaptureSource = nil }
                status = "正在等待原神重新启动，实时触发会自动恢复。"
            }
            isAutoPicking = false
            realtimeTask = nil
            updateStoryAudio()
            resumeRealtimeIfReady()
        }
    }

    private func runRealtime(in app: NSRunningApplication, story: AutoStoryTrigger,
                             quickTeleport: QuickTeleportTrigger, mapMask: MapMaskTrigger,
                             skillCooldown: SkillCooldownTrigger, autoEat: AutoEatTrigger) async throws {
        let storyLogger = Logger(subsystem: "io.bettergi.mac.prototype", category: "AutoStory")
        pickTransitionSince = nil
        pickNameFallback = .init()
        lastPickScroll = nil
        let teleportLogger = Logger(subsystem: "io.bettergi.mac.prototype", category: "QuickTeleport")
        var lastInput: ContinuousClock.Instant?
        var lastPickedCapture: ContinuousClock.Instant?
        var storyCaptureIssue: String?
        var teleportIssue: String?

        func showStoryCaptureIssue(_ message: String) {
            if storyCaptureIssue != message {
                storyCaptureIssue = message
                storyLogger.notice("\(message, privacy: .public)")
            }
            if status != message { status = message }
        }

        while !app.isTerminated, !maps.isRecording, hasRealtimeTriggers {
            try Task.checkCancellation()
            if storyActive { await story.prepare() }
            guard PlayCoverGame.isForeground(app) else {
                story.reset()
                quickTeleport.reset()
                mapMask.reset()
                skillCooldown.reset()
                autoEat.reset()
                let message = storyActive || quickTeleportActive || mapMaskActive || skillCooldownActive
                    || autoEatActive
                    ? (storyCaptureIssue ?? "实时触发已暂停，切回原神后继续。") : "自动拾取已暂停，切回原神后继续。"
                if status != message { status = message }
                try await Task.sleep(for: .milliseconds(50))
                continue
            }

            let preferredID = preferredGameWindowID
            let runStory = storyActive
            let runTeleport = quickTeleportActive
            let runMapMask = mapMaskActive
            let runSkillCooldown = skillCooldownActive
            let runAutoEat = autoEatActive
            let picking = isAutoPicking
            let pickKey = autoPickKey
            if (picking || runStory || runTeleport || runAutoEat), !CGPreflightPostEventAccess() { try requireInputAccess() }
            let isCurrent: @MainActor () -> Bool = {
                !Task.isCancelled && PlayCoverGame.isForeground(app) && self.preferredGameWindowID == preferredID
                    && self.autoPickKey == pickKey && self.storyActive == runStory
                    && self.isAutoPicking == picking && self.quickTeleportActive == runTeleport
                    && self.mapMaskActive == runMapMask && self.skillCooldownActive == runSkillCooldown
                    && self.autoEatActive == runAutoEat
                    && self.hasRealtimeTriggers && self.operation == nil && !self.maps.isRecording
            }
            do {
                let cached = cachedGameCaptureSource(in: app)
                let previousID = preferredID ?? cached?.windowID
                let trackSize = runStory || runTeleport || runMapMask || runSkillCooldown || runAutoEat
                let sizeBeforeLookup = trackSize ? previousID.flatMap {
                    PlayCoverGame.windowSize($0, processID: app.processIdentifier)
                } : nil
                let source: PlayCoverGame.WindowSource?
                if runStory {
                    // 台前调度的缩略窗会沿用同一个窗口 ID。每次回到前台都重新读取尺寸。
                    source = try await PlayCoverGame.findWindow(processID: app.processIdentifier, windowID: preferredID)
                } else if runTeleport || runMapMask || runSkillCooldown {
                    source = try await refreshGameCaptureSource(in: app)
                } else if let cached {
                    source = cached
                } else {
                    source = try await refreshGameCaptureSource(in: app)
                }
                try Task.checkCancellation()
                guard isCurrent() else { continue }
                guard let source else { throw PlayCoverGame.CaptureUnavailable() }

                let captureWindowSize: CGSize?
                if runStory {
                    _ = try AutoStoryVision.recognitionSize(width: Int(source.width.rounded()), height: Int(source.height.rounded()))
                }
                if trackSize {
                    guard let size = PlayCoverGame.windowSize(source.windowID, processID: app.processIdentifier),
                          previousID != source.windowID || sizeBeforeLookup == size else {
                        throw PlayCoverGame.CaptureUnavailable()
                    }
                    captureWindowSize = size
                } else {
                    captureWindowSize = nil
                }
                if runStory {
                    status = "自动剧情已就绪，等待识别对话。"
                    storyLogger.notice("自动剧情已接入实时取帧，窗口 \(source.windowID)，与拾取共用 \(picking)。")
                } else if runTeleport, !picking {
                    status = "快速传送已就绪，等待大地图中的传送点。"
                } else if runMapMask, !picking {
                    status = "地图遮罩已就绪，等待识别地图。"
                } else if runSkillCooldown, !picking {
                    status = "冷却提示已就绪，等待识别单人四角色队伍。"
                } else if runAutoEat, !picking {
                    status = "自动吃药已就绪，等待检测红血或复活图标。"
                }
                let teleportGame = runTeleport ? MapGameSession(app: app, source: source) : nil
                gameCaptureSource = (source, preferredID)
                updateStoryAudio()

                // 这里只在取帧监视和单帧回退时检查，拾取的每帧处理仍走原有热路径。
                let sourceIsCurrent: @MainActor () -> Bool = {
                    guard let size = PlayCoverGame.windowSize(source.windowID, processID: app.processIdentifier) else { return false }
                    return captureWindowSize.map { $0 == size } ?? true
                }

                func submitOverlays(_ image: CGImage, surfaceContent: CGRect?, displayedAt: ContinuousClock.Instant,
                                    repeated: Bool, streamGeneration: UInt64?, canObserve: @escaping @MainActor () -> Bool) {
                    let isValid: @MainActor () -> Bool = { canObserve() && sourceIsCurrent() }
                    if runSkillCooldown {
                        skillCooldown.submit(image, surfaceContent: surfaceContent, at: displayedAt,
                                             repeated: repeated, app: app, windowID: source.windowID,
                                             isCurrent: isValid, onCoOp: {
                            self.setSkillCooldownEnabled(false)
                            self.presentMessage("检测到联机状态，已关闭冷却提示。")
                        })
                    }
                    if runMapMask, let captureWindowSize {
                        mapMask.submit(image, surfaceContent: surfaceContent, at: displayedAt,
                                       repeated: repeated, streamGeneration: streamGeneration,
                                       app: app, windowID: source.windowID, windowSize: captureWindowSize, isCurrent: isValid)
                    }
                }

                func consume(_ image: CGImage, capturedAt: ContinuousClock.Instant,
                             at displayedAt: ContinuousClock.Instant, maxAge: Duration,
                             pixels: PickFramePixels? = nil,
                             canConsume: @escaping @MainActor () -> Bool) async throws {
                    if let teleportGame {
                        do {
                            let inMap = try await quickTeleport.process(image, displayedAt: displayedAt, maxAge: maxAge,
                                                                        game: teleportGame, app: app, isCurrent: {
                                canConsume() && self.quickTeleportCanInput
                            }, windowSizeIsCurrent: sourceIsCurrent, report: {
                                if canConsume() { self.status = $0 }
                            })
                            if inMap { return }
                        } catch {
                            try Task.checkCancellation()
                            quickTeleport.reset(retryAfter: .seconds(1))
                            if canConsume(), self.quickTeleportCanInput, teleportIssue != error.localizedDescription {
                                teleportIssue = error.localizedDescription
                                self.status = "快速传送暂时无法运行：\(error.localizedDescription)"
                                teleportLogger.error("\(error.localizedDescription, privacy: .public)")
                            }
                        }
                    }
                    func storyOwnsFrame() async throws -> Bool {
                        do {
                            return try await story.process(image, displayedAt: displayedAt, maxAge: maxAge, source: source,
                                                           app: app, windowSize: captureWindowSize,
                                                           key: pickKey, keyCode: autoPickKeyCode,
                                                           isCurrent: canConsume, report: { message in
                                                               if self.status != message { self.status = message }
                                                           }, receivedFrame: {
                                                               if storyCaptureIssue != nil {
                                                                   storyCaptureIssue = nil
                                                                   self.status = "自动剧情已就绪，等待识别对话。"
                                                               }
                                                           })
                        } catch {
                            try Task.checkCancellation()
                            if canConsume() { showStoryCaptureIssue(error.localizedDescription) }
                            return true
                        }
                    }

                    // 静止样本可补判一次过期或未就绪的识别，但同一个采集样本最多发送一次交互。
                    let shouldReadPick = isAutoPicking && capturedAt != lastPickedCapture
                    let pickMaxAge = runTeleport && !runStory ? min(maxAge, .milliseconds(150)) : maxAge
                    let previousInput = lastInput
                    let ocrEngine = pickOCREngine
                    let canPick: @MainActor () -> Bool = {
                        canConsume() && self.isAutoPicking && self.pickOCREngine == ocrEngine
                    }
                    let prepared: PickFrameRecognition?
                    if runStory && shouldReadPick && teleportGame == nil && story.canPreparePickConcurrently {
                        // 同帧只并行做识别。名单判断和输入必须等剧情确认让出画面。
                        async let earlyPick = prepareAutoPickFrame(image, pixels: pixels, displayedAt: displayedAt,
                                                                   maxAge: pickMaxAge, lastInput: previousInput,
                                                                   pickKey: pickKey, ocrEngine: ocrEngine, isCurrent: canPick)
                        if try await storyOwnsFrame() {
                            _ = try? await earlyPick
                            pickNameFallback = .init()
                            return
                        }
                        prepared = try await earlyPick
                    } else {
                        if runStory, try await storyOwnsFrame() {
                            pickNameFallback = .init()
                            return
                        }
                        prepared = shouldReadPick ? try await prepareAutoPickFrame(image, pixels: pixels, displayedAt: displayedAt,
                            maxAge: pickMaxAge, lastInput: previousInput, pickKey: pickKey,
                            ocrEngine: ocrEngine, isCurrent: canPick) : nil
                    }
                    if let prepared {
                        lastInput = try await processAutoPickFrame(image, prepared: prepared, displayedAt: displayedAt,
                                                                   maxAge: pickMaxAge, lastInput: previousInput,
                                                                   pickKey: pickKey, ocrEngine: ocrEngine, in: app, isCurrent: canPick)
                        if lastInput != previousInput {
                            lastPickedCapture = capturedAt
                            return
                        }
                    }
                    if runAutoEat {
                        do {
                            try await autoEat.process(image, displayedAt: displayedAt, maxAge: maxAge,
                                                      checkInterval: .milliseconds(self.autoEatSettings[.check]),
                                                      eatInterval: .milliseconds(self.autoEatSettings[.eat]),
                                                      isCurrent: { canConsume() && self.autoEatActive && sourceIsCurrent() }) {
                                try await PlayCoverGame.tap(kVK_ANSI_Z, in: app, holdDuration: .milliseconds(30))
                            }
                        } catch {
                            try Task.checkCancellation()
                            if canConsume() { self.status = "自动吃药暂时无法运行：\(error.localizedDescription)" }
                        }
                    }
                }

                func observeOverlays(_ frame: PickFrameStream.Frame, _ canObserve: @escaping @MainActor () -> Bool) {
                    submitOverlays(frame.windowImage, surfaceContent: frame.surfaceContent, displayedAt: frame.displayedAt,
                                   repeated: frame.repeated, streamGeneration: frame.generation, canObserve: canObserve)
                }

                while isCurrent(), sourceIsCurrent() {
                    defer {
                        if runMapMask { mapMask.reset(captureChanged: true) }
                    }
                    let frameRateRevision = pickFrameRateRevision
                    let framesPerSecond = Int32(picking ? pickFrameRate : (runSkillCooldown ? 30 : 20))
                    // 单独结束旧捕获流，让窗口、识别进程和各触发器的状态留在本轮。
                    let isCaptureCurrent: @MainActor () -> Bool = {
                        isCurrent() && (!picking || self.pickFrameRateRevision == frameRateRevision)
                    }
                    do {
                        try await PickFrameStream.run(source: source, isCurrent: isCaptureCurrent, sourceIsCurrent: sourceIsCurrent,
                                                      framesPerSecond: framesPerSecond,
                                                      maximumSize: CGSize(width: picking ? 3888 : 1920, height: 1080),
                                                      capturesFullWindow: runMapMask || runSkillCooldown,
                                                      observe: runSkillCooldown || runMapMask ? observeOverlays : nil) { frame, canConsume in
                            try await consume(frame.image, capturedAt: frame.capturedAt, at: frame.displayedAt,
                                              maxAge: .milliseconds(runStory || runTeleport ? 200 : 150),
                                              pixels: frame.pixels,
                                              canConsume: canConsume)
                        }
                        if isCaptureCurrent() { break }
                    } catch is PickFrameStream.Unavailable {
                        // 回退期间保留触发器状态；移动中也必须继续复查，不能把拾取绑定到松键。
                        if runMapMask { mapMask.reset(captureChanged: true) }
                        let deadline = ContinuousClock.now + .seconds(2)
                        while isCaptureCurrent(), sourceIsCurrent(), ContinuousClock.now < deadline {
                            let started = ContinuousClock.now
                            let image = try await PlayCoverGame.capture(source: source)
                            let canUseScreenshot: @MainActor () -> Bool = { isCaptureCurrent() && sourceIsCurrent() }
                            guard canUseScreenshot() else { break }
                            submitOverlays(image, surfaceContent: nil, displayedAt: started, repeated: false,
                                           streamGeneration: nil, canObserve: canUseScreenshot)
                            let previous = lastInput
                            try await consume(image, capturedAt: started, at: started, maxAge: .milliseconds(750),
                                              canConsume: canUseScreenshot)
                            let remaining = previous == lastInput ? .milliseconds(triggerInterval) - (ContinuousClock.now - started)
                                : .milliseconds(10)
                            let wait = min(remaining, deadline - ContinuousClock.now)
                            if wait > .zero { try await Task.sleep(for: wait) }
                        }
                    }
                }
            } catch let error as AutoStoryVision.UnsupportedFrameSize {
                showStoryCaptureIssue(error.localizedDescription)
                gameCaptureSource = nil
                try await Task.sleep(for: .milliseconds(250))
            } catch let error as PickPromptRecognizer.UnsupportedFrameSize {
                status = "\(error.localizedDescription) 正在重新查找原神窗口。"
                try await Task.sleep(for: .milliseconds(100))
            } catch is PlayCoverGame.CaptureUnavailable {
                status = "正在等待游戏画面。请还原原神窗口。"
                try await Task.sleep(for: .milliseconds(250))
            }
            story.reset()
            quickTeleport.reset()
            mapMask.reset()
            skillCooldown.reset()
            autoEat.reset()
            gameCaptureSource = nil
        }
    }

    /// 读取本帧的提示和必要的名称，剧情与拾取互斥的决定由调用方做出。
    private func prepareAutoPickFrame(_ image: CGImage, pixels: PickFramePixels?,
                                      displayedAt: ContinuousClock.Instant, maxAge: Duration,
                                      lastInput: ContinuousClock.Instant?, pickKey: String, ocrEngine: PickOCREngine,
                                      isCurrent: @MainActor () -> Bool) async throws -> PickFrameRecognition? {
        try Task.checkCancellation()
        let sinceLastInput = lastInput.map { displayedAt - $0 }
        // 流可能在按键期间收到帧，松开后的 10 ms 内仍跳过这些画面。
        if let sinceLastInput, sinceLastInput < .milliseconds(10) { return nil }
        guard isCurrent(), ContinuousClock.now - displayedAt <= maxAge else { return nil }
        let started = ContinuousClock.now
        let filter = nameFilter
        let transitionAge = pickTransitionSince.map { displayedAt - $0 }
        let transitionWaitExpired = PickFrameRunner.transitionWaitExpired(transitionAge)
        let match = try await detectPrompt(in: image, pixels: pixels, pickKey: pickKey, started: displayedAt,
                                           needsName: filter.decisionWithoutName(isExcludedIcon: false) == nil,
                                           needsExcludedName: filter.decisionWithoutName(isExcludedIcon: true) == nil,
                                           transitionWaitExpired: transitionWaitExpired, ocrEngine: ocrEngine)
        return PickFrameRecognition(prompt: match, started: started, finished: .now, transitionAge: transitionAge)
    }

    /// 剧情放行后，按名单和当前帧有效期检查，再投递一次输入。
    private func processAutoPickFrame(_ image: CGImage, prepared: PickFrameRecognition,
                                      displayedAt: ContinuousClock.Instant, maxAge: Duration,
                                      lastInput: ContinuousClock.Instant?, pickKey: String, ocrEngine: PickOCREngine,
                                      in app: NSRunningApplication,
                                      isCurrent: @MainActor () -> Bool) async throws -> ContinuousClock.Instant? {
        guard isCurrent(), ContinuousClock.now - displayedAt <= maxAge else { return lastInput }
        let match = prepared.prompt
        let transitionAge = prepared.transitionAge

        if match.isTransitioning {
            if pickTransitionSince == nil { pickTransitionSince = displayedAt }
        } else {
            pickTransitionSince = nil
        }
        guard match.detected else {
            pickNameFallback = .init()
            if match.requiresScroll, canScrollPickList() {
                lastPickScroll = .now
                do {
                    try await PlayCoverGame.scroll(lines: -2, in: app)
                    status = "拾取列表较长，正在向下滚动。"
                } catch {
                    try Task.checkCancellation()
                    if isCurrent() { status = "滚动拾取列表失败：\(error.localizedDescription)" }
                }
            } else {
                status = "自动拾取运行中，等待 \(pickKey) 提示。"
            }
            return lastInput
        }

        if match.isLKeyPresent {
            pickNameFallback = .init()
            status = "检测到 L 键提示，跳过本次交互。"
            return lastInput
        }

        if match.isTransitioning && !PickFrameRunner.transitionWaitExpired(transitionAge) {
            pickNameFallback = .init()
            status = "拾取列表正在变化，等待下一帧。"
            return lastInput
        }

        let prefetchedName: ItemNameResult?
        if ocrEngine == .automatic, match.text.isEmpty,
           nameFilter.decisionWithoutName(isExcludedIcon: match.isExcludedIcon) == nil {
            if match.nameAttempted == true, let sample = ItemNameRecognizer.prepare(in: image, prompt: match) {
                if let observation = pickNameObservation, observation.key == sample.key,
                   ContinuousClock.now - observation.finishedAt <= .milliseconds(200) {
                    prefetchedName = observation.result
                } else {
                    let waitForCurrentResult = pickNameFallback.shouldWaitForCurrentResult(match, at: displayedAt)
                    guard pickNameBackgroundTask == nil, pickNameFallback.shouldRecognize(match, at: displayedAt) else {
                        return lastInput
                    }
                    if !waitForCurrentResult {
                        recognizePickNameInBackground(sample, pickKey: pickKey)
                        return lastInput
                    }
                    prefetchedName = nil
                }
            } else {
                guard pickNameFallback.shouldRecognize(match, at: displayedAt) else { return lastInput }
                prefetchedName = nil
            }
        } else {
            pickNameFallback = .init()
            prefetchedName = nil
        }

        let decision = try await evaluatePick(match: match, in: image, pickKey: pickKey, ocrEngine: ocrEngine,
                                              retryPaddle: match.nameAttempted != true, prefetchedName: prefetchedName)
        guard isCurrent() else { return lastInput }
        guard decision.shouldPick else {
            status = decision.reason
            return lastInput
        }

        do {
            let sent = try await PickFrameRunner.run(prompt: match,
                                                     transitionAge: transitionAge, isForeground: {
                isCurrent() && ContinuousClock.now - displayedAt <= maxAge
            }) {
                try await PlayCoverGame.tap(autoPickKeyCode, in: app, holdDuration: .milliseconds(10)) { downAt in
                    Self.pickLogger.debug("\(pickKey, privacy: .public) 已发送 · 帧到键 \(Self.milliseconds(downAt - displayedAt)) ms · 请求 \(Self.milliseconds(prepared.finished - prepared.started)) ms · 返回到键 \(Self.milliseconds(downAt - prepared.finished)) ms · 名称引擎 \(match.nameEngine ?? "", privacy: .public)")
                }
            }
            if sent {
                pickTransitionSince = nil
                pickNameFallback = .init()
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

    /// Vision 可以比几帧画面更慢，后台任务只交回识别结果，下一帧复核像素后再按名单处理。
    private func recognizePickNameInBackground(_ sample: ItemNameRecognizer.Sample, pickKey: String) {
        pickNameBackgroundTask = Task { [weak self, itemNameRecognizer] in
            defer { self?.pickNameBackgroundTask = nil }
            let started = ContinuousClock.now
            guard let result = try? await itemNameRecognizer.recognize(sample), !Task.isCancelled else { return }
            let finished = ContinuousClock.now
            self?.pickNameObservation = PickNameObservation(key: sample.key, result: result, finishedAt: finished)
            let elapsed = Self.milliseconds(finished - started)
            if elapsed >= 25 {
                Self.pickLogger.debug("\(pickKey, privacy: .public) 后台 Vision 名称识别 \(elapsed) ms")
            }
        }
    }

    /// 滚动图标只在本帧没有提示时生效，并限制为每 250 ms 最多一次。
    private func canScrollPickList() -> Bool {
        guard let lastPickScroll else { return true }
        return ContinuousClock.now - lastPickScroll >= .milliseconds(250)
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
        guard let app = realtimeApplication else {
            hasGame = false
            gameAvailability = .notRunning
            gameCaptureSource = nil
            updateStoryAudio()
            return
        }
        hasGame = true
        updateStoryAudio()
        if realtimeTask != nil, cachedGameCaptureSource(in: app) != nil {
            gameAvailability = .ready
        } else {
            do {
                let source = try await refreshGameCaptureSource(in: app)
                gameAvailability = source == nil ? .windowUnavailable : .ready
            } catch {
                gameCaptureSource = nil
                gameAvailability = .windowUnavailable
            }
        }
        resumeRealtimeIfReady()
    }

    private func resumeRealtimeIfReady() {
        guard operation == nil, !maps.isRecording, let app = realtimeApplication else { return }
        let wantsPick = autoPickEnabled && autoPickRestorePending && gameAvailability == .ready
        let wantsTeleport = quickTeleportActive && gameAvailability == .ready
        let wantsMapMask = mapMaskActive && gameAvailability == .ready
        let wantsSkillCooldown = skillCooldownActive && gameAvailability == .ready
        let wantsAutoEat = autoEatActive && gameAvailability == .ready
        guard storyActive || wantsPick || wantsTeleport || wantsMapMask || wantsSkillCooldown
                || wantsAutoEat else { return }
        if let realtimeTask {
            if wantsPick, !realtimeTask.isCancelled {
                isAutoPicking = true
                autoPickRestorePending = false
            }
            return
        }
        startRealtime(in: app)
    }

    /// 诊断独立取音。正常语音等待只在剧情触发已启用时采样。
    private func updateStoryAudio() {
        let diagnostics = storySettings.enabled(.diagnostics)
        let waiting = storyActive && operation == nil && storySettings.enabled(.waitForVoice)
            && storySettings.duration(.voiceTimeout) > .zero
        let processID = diagnostics || waiting ? realtimeApplication?.processIdentifier : nil
        storyAudio.reconcile(processID: processID, diagnostics: diagnostics)
    }

    /// 自动查找并连接原神主窗口。
    func startCapture() {
        guard canStartCapture else { return }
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
        run(in: app, allowWhilePicking: true) { app in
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
            resumeRealtimeIfReady()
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
        if manual, !canStartCapture {
            throw PlayCoverGame.failure("请先停止当前截图器或任务，再连接所选窗口。")
        }
        captureConnection = (source.target, app)
        gameCaptureSource = (source, preferredGameWindowID)
        gameAvailability = .ready
        storyRunRequested = source.target.isGame
        quickTeleportRunRequested = source.target.isGame && quickTeleportSettings.enabled
        mapMaskRunRequested = source.target.isGame && mapMask.enabled
        skillCooldownRunRequested = source.target.isGame && skillCooldownSettings.enabled
        autoEatRunRequested = source.target.isGame && autoEatSettings.enabled
        dismissToast()
        hasGame = true
        frame = image
        let name = source.target.title.isEmpty ? source.target.applicationName : source.target.title
        status = "已连接「\(name)」，捕获尺寸 \(image.width) × \(image.height)。"
        updateStoryAudio()
        resumeRealtimeIfReady()
    }

    /// 停止当前任务并解除截图器绑定。
    func stopCapture() {
        cancel()
        dismissToast()
        captureConnection = nil
        gameCaptureSource = nil
        updateStoryAudio()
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
            let ocrEngine = self.pickOCREngine
            let match = try await self.capturePrompt(in: app, ocrEngine: ocrEngine)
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
            let name = try await self.readItemName(match: match, in: self.frame, pickKey: self.autoPickKey,
                                                   ocrEngine: ocrEngine)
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
            let ocrEngine = self.pickOCREngine
            let match = try await self.capturePrompt(in: app, ocrEngine: ocrEngine)
            guard match.detected else {
                self.status = "未发现 \(self.autoPickKey) 提示（最高匹配度 \(match.score.formatted(.percent.precision(.fractionLength(0))))）。"
                return
            }
            let decision = try await self.evaluatePick(match: match, in: self.frame, pickKey: self.autoPickKey,
                                                       ocrEngine: ocrEngine)
            guard ocrEngine == self.pickOCREngine else {
                self.status = "拾取文字识别引擎已切换，请重新尝试拾取。"
                return
            }
            guard decision.shouldPick else {
                self.status = decision.reason
                return
            }

            try await PlayCoverGame.tap(self.autoPickKeyCode, in: app)
            self.status = "已发送 \(self.autoPickKey)，正在复查提示…"
            try await Task.sleep(for: .milliseconds(250))
            let remaining = try await self.capturePrompt(in: app, ocrEngine: self.pickOCREngine)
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
        resumeRealtimeIfReady()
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
                let decision = try await self.evaluatePick(match: prompt, in: image, pickKey: self.autoPickKey,
                                                           ocrEngine: .automatic)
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
        if let cachedNameFilter { return cachedNameFilter }
        let isBlacklist = pickFilterMode == .blacklist
        let filter = PickNameFilter(enabled: nameFilterEnabled, mode: pickFilterMode, rules: pickNameRules,
                              skipNonPickIcons: skipNonPickIcons, ignoredKeywords: isBlacklist ? ignoredKeywords : "",
                              excludedNames: isBlacklist
                                  ? blacklistExcludedNames
                                  : (whitelistExcludedEnabled ? whitelistExcludedNames : ""),
                              fuzzyExcludedNames: isBlacklist ? blacklistFuzzyNames : "",
                              allowedNames: isBlacklist
                                  ? (blacklistAllowedEnabled ? blacklistAllowedNames : "")
                                  : whitelistAllowedNames)
        cachedNameFilter = filter
        return filter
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
        cachedNameFilter = nil
        filterSaveTask?.cancel()
        filterSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.saveFilterSettings()
        }
    }

    private func readItemName(match: PickPrompt, in image: CGImage?, pickKey: String,
                              ocrEngine: PickOCREngine, retryPaddle: Bool = true) async throws -> String? {
        if !match.text.isEmpty {
            // 进程已经识别了本帧名称，无需再裁剪、计算指纹或调用另一个 actor。
            itemNameMilliseconds = 0
            lastItemName = match.text
            return match.text
        }
        guard ocrEngine == .automatic, let image else {
            itemNameMilliseconds = 0
            lastItemName = ""
            return nil
        }
        let started = ContinuousClock.now
        let result = try await itemNameRecognizer.recognize(in: image, prompt: match,
                                                            paddle: retryPaddle ? recognizer : nil, pickKey: pickKey)
        try Task.checkCancellation()
        let elapsed = Self.milliseconds(ContinuousClock.now - started)
        itemNameMilliseconds = elapsed
        if elapsed >= 25 {
            Self.pickLogger.debug("\(pickKey, privacy: .public) 后备名称识别 \(elapsed) ms · 重试 Paddle \(retryPaddle)")
        }
        let name = result.text.isEmpty ? nil : result.text
        lastItemName = name ?? ""
        return name
    }

    private func evaluatePick(match: PickPrompt, in image: CGImage?, pickKey: String, ocrEngine: PickOCREngine,
                              retryPaddle: Bool = true, prefetchedName: ItemNameResult? = nil) async throws -> PickDecision {
        let filter = nameFilter
        if let decision = filter.decisionWithoutName(isExcludedIcon: match.isExcludedIcon) {
            lastItemName = ""
            lastPickDecision = decision.reason
            return decision
        }
        let name: String?
        if let prefetchedName {
            name = prefetchedName.text.isEmpty ? nil : prefetchedName.text
            itemNameMilliseconds = 0
            lastItemName = prefetchedName.text
        } else {
            name = try await readItemName(match: match, in: image, pickKey: pickKey,
                                          ocrEngine: ocrEngine, retryPaddle: retryPaddle)
        }
        let decision = nameFilter.decide(name, isExcludedIcon: match.isExcludedIcon)
        lastPickDecision = decision.reason
        return decision
    }

    private func capturePrompt(in app: NSRunningApplication, ocrEngine: PickOCREngine) async throws -> PickPrompt {
        try Task.checkCancellation()
        let started = ContinuousClock.now
        let image = try await captureGameFrame(in: app)
        try Task.checkCancellation()
        frame = image
        return try await detectPrompt(in: image, pickKey: autoPickKey, started: started, needsName: true,
                                      needsExcludedName: true, ocrEngine: ocrEngine)
    }

    /// 持续取帧时直接使用回调交付的像素，不让预览持有流的缓冲区。
    private func detectPrompt(in image: CGImage, pixels: PickFramePixels? = nil, pickKey: String,
                              started: ContinuousClock.Instant, needsName: Bool = false,
                              needsExcludedName: Bool = false, transitionWaitExpired: Bool = false,
                              ocrEngine: PickOCREngine) async throws -> PickPrompt {
        let match: PickPrompt
        do {
            match = try await recognizer.detect(in: image, pixels: pixels, pickKey: pickKey, needsName: needsName,
                                                needsExcludedName: needsExcludedName,
                                                transitionWaitExpired: transitionWaitExpired, ocrEngine: ocrEngine)
        } catch let error as PickPromptRecognizer.UnsupportedFrameSize {
            gameCaptureSource = nil
            throw error
        }
        try Task.checkCancellation()
        recognitionMilliseconds = Self.milliseconds(ContinuousClock.now - started)
        return match
    }

    private static func milliseconds(_ duration: Duration) -> Int {
        let (seconds, attoseconds) = duration.components
        return Int(seconds * 1_000 + attoseconds / 1_000_000_000_000_000)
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
        guard let connection = captureConnection, connection.window.isGame, !connection.app.isTerminated else { return nil }
        return connection.window.id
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
        guard !app.isTerminated, preferredID == preferredGameWindowID else { return nil }
        // 手动连接过原神时，用重启后同一服务器版本的新主窗口更新截图器目标。
        if let source, let connection = captureConnection, connection.window.isGame,
           connection.app.isTerminated, connection.app.bundleIdentifier == app.bundleIdentifier {
            captureConnection = (source.target, app)
        }
        gameCaptureSource = source.map { (window: $0, preferredID: preferredGameWindowID) }
        return source
    }

    /// 通用截图窗口不会改变拾取的原神目标。剧情始终使用截图器明确选中的原神窗口。
    private var realtimeApplication: NSRunningApplication? {
        if let connection = captureConnection, connection.window.isGame {
            if !connection.app.isTerminated { return connection.app }
            guard let bundleIdentifier = connection.app.bundleIdentifier else { return nil }
            return NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first { !$0.isTerminated }
        }
        return PlayCoverGame.running
    }

    /// 已连接时使用所选应用；连接的应用退出后由用户停止并重新选窗。
    private var gameApplication: NSRunningApplication? {
        if let captureConnection { return captureConnection.app.isTerminated ? nil : captureConnection.app }
        return PlayCoverGame.running
    }

    private func run(_ action: @escaping @MainActor (NSRunningApplication) async throws -> Void) {
        guard !isBusy else { return }
        guard let app = gameApplication else {
            hasGame = false
            status = captureStarted ? "所选应用已退出，请停止截图器并重新连接。"
                : "请先用 PlayCover 启动原神，再试一次。"
            return
        }
        run(in: app, action)
    }

    /// 共享已经定位到目标应用的任务生命周期与取消入口。
    private func run(in app: NSRunningApplication, allowWhilePicking: Bool = false, music: MusicAlbumTask.Mode? = nil,
                     _ action: @escaping @MainActor (NSRunningApplication) async throws -> Void) {
        guard operation == nil, allowWhilePicking || !isAutoPicking else { return }
        let endingRealtime = realtimeTask
        if isAutoPicking { autoPickRestorePending = true }
        endingRealtime?.cancel()
        mapMaskOverlay.hide()
        skillCooldownTrigger?.reset()
        hasGame = true
        status = "正在处理…"
        musicMode = music
        operation = Task {
            await endingRealtime?.value
            do {
                try Task.checkCancellation()
                try await action(app)
            } catch is CancellationError {
                status = "操作已取消。"
            } catch {
                if music != nil { showToast(error.localizedDescription) }
                else { status = error.localizedDescription }
            }
            await recognizer.close()
            musicMode = nil
            operation = nil
            resumeRealtimeIfReady()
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
