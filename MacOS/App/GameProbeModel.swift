import AppKit
import Carbon.HIToolbox
import Observation
import os
import UniformTypeIdentifiers

/// 管理截图、独立任务和共用取帧的前台实时触发器。
@MainActor
@Observable
final class GameProbeModel {
    /// 记录换装开关、目标乐器和失败原因，便于弹窗消失后排查。
    private static let instrumentLogger = Logger(subsystem: "io.bettergi.mac.prototype", category: "Instrument")
    private static let pickLogger = Logger(subsystem: "io.bettergi.mac.prototype", category: "AutoPick")
    private static let routeLogger = Logger(subsystem: "io.bettergi.mac.prototype", category: "MapRoute")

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
    /// 独立钓鱼设置与运行标记，路线钓鱼不占用此按钮。
    var fishingSettings = AutoFishingSettings() {
        didSet { fishingSettings.save() }
    }
    /// 原生方案的鱼饵偏好与原版昼夜策略独立存放。
    var faritoneBait = FaritoneBait(rawValue: UserDefaults.standard.integer(forKey: "FaritoneFishingBait")) ?? .current {
        didSet { UserDefaults.standard.set(faritoneBait.rawValue, forKey: "FaritoneFishingBait") }
    }
    private(set) var fishingRunning = false
    /// 切回 BetterFI 后仍能看到最近一次钓鱼的进度或错误。
    private(set) var fishingStatus = ""

    /// 同步卡片、游戏浮层和系统日志，不记录画面、令牌或角色信息。
    private func reportFishing(_ message: String) {
        fishingStatus = message
        status = message
        Logger(subsystem: "io.bettergi.mac.prototype", category: "Fishing").notice("\(message, privacy: .public)")
    }

    let musicAlbumSettings = MusicAlbumSettings()
    /// 自由演奏曲库跨页面保留播放进度。
    let instrument = InstrumentPlayer()
    let autoFightSettings = AutoFightSettings()
    let autoComboSettings = AutoComboSettings()
    let storyShortcuts = AutoStoryShortcuts()
    let quickTeleportSettings = QuickTeleportSettings()
    let mapMask = MapMaskModel()
    let skillCooldownSettings = SkillCooldownSettings()
    let autoEatSettings = AutoEatSettings()
    @ObservationIgnored private lazy var skillCooldownOverlay = SkillCooldownOverlay(settings: skillCooldownSettings)
    @ObservationIgnored private var skillCooldownTrigger: SkillCooldownTrigger?
    @ObservationIgnored private lazy var mapMaskOverlay = MapMaskOverlay(model: mapMask)
    @ObservationIgnored private let gameLogOverlay = GameLogOverlay()
    @ObservationIgnored private let faritoneRelay = FaritoneRelayManager()
    @ObservationIgnored private var realtimeTask: Task<Void, Never>?
    @ObservationIgnored private var nativeInteractionTask: Task<Void, Never>?
    @ObservationIgnored private var nativeCooldownTask: Task<Void, Never>?
    private var nativePickupTask: Task<Void, Never>?
    @ObservationIgnored private var taskPickupClient: FaritoneRouteTelemetry?
    private var storyRunRequested = false
    private var quickTeleportRunRequested = false
    private var mapMaskRunRequested = false
    private var skillCooldownRunRequested = false
    private var autoEatRunRequested = false
    private(set) var status = "正在检查连接…" {
        didSet { if gameLogOverlayEnabled, oldValue != status { gameLogOverlay.append(status) } }
    }
    var gameLogOverlayEnabled = UserDefaults.standard.object(forKey: "GameLogOverlayEnabled") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(gameLogOverlayEnabled, forKey: "GameLogOverlayEnabled")
            if !gameLogOverlayEnabled { gameLogOverlay.detach() }
            else if let captureConnection, captureConnection.window.isGame {
                gameLogOverlay.attach(to: captureConnection.app, windowID: captureConnection.window.id)
                gameLogOverlay.append(status)
            }
        }
    }
    private(set) var frame: CGImage?
    private(set) var hasGame = false
    private static let captureStartWarningText = "请先启动原神或指定原神窗口！"
    private static let genshinDetectionWarningText = "未检测到原神.app！"
    private(set) var toast: Toast?
    private var captureConnection: (window: PlayCoverGame.WindowTarget, app: NSRunningApplication)?
    /// 按用户的选窗偏好缓存拾取源，包括自动回退到主窗口的情况。
    private var gameCaptureSource: (window: PlayCoverGame.WindowSource, preferredID: CGWindowID?)?
    /// Faritone 的启动按钮只恢复原生触发器，不创建截图会话。
    private var nativeStarted = false
    var captureStarted: Bool { gameControlScheme == .faritone ? nativeStarted : captureConnection != nil }
    /// 持续取帧不可用时的截图复查间隔，单位为毫秒。
    private(set) var triggerInterval = 50
    private static let triggerIntervalKey = "RealtimeTriggerIntervalMilliseconds"
    private(set) var gameControlScheme = GameControlScheme.betterGI
    private static let gameControlSchemeKey = "GameControlScheme"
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
    var backgroundRunningEnabled = UserDefaults.standard.bool(forKey: "BackgroundRunningEnabled") {
        didSet { UserDefaults.standard.set(backgroundRunningEnabled, forKey: "BackgroundRunningEnabled") }
    }
    private var nativeBackground: Bool { gameControlScheme == .faritone && backgroundRunningEnabled }
    /// 自动拾取开关持久化状态。与当前是否已取得前台运行槽分开保存。
    private(set) var autoPickEnabled = false
    /// 当前用于提示识别和投递输入的拾取键。
    private(set) var autoPickKey = "F"
    private(set) var gameAvailability = GameAvailability.notRunning
    private(set) var isAutoPicking = false
    /// 千音雅集占用当前任务槽时，页面可以直接停止演奏。
    private(set) var musicMode: MusicAlbumTask.Mode?
    private(set) var autoFightRunning = false
    private(set) var autoComboRunning = false
    private(set) var comboBuildRunning = false
    private(set) var comboPlan: AutoComboPlan?
    @ObservationIgnored private var comboModelRequest: Task<Void, Never>?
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
    @ObservationIgnored private var pickupRulesRevision: UInt64 = 0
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
    var isSoloTaskRunning: Bool { operation != nil }
    var isBusy: Bool { isSoloTaskRunning || isAutoPicking || nativePickupTask != nil }
    var canStartCapture: Bool { !captureStarted && operation == nil }
    var canStopTask: Bool { isBusy || maps.isRecording || hasRealtimeTriggers || wantsNativeInteractions || wantsNativeCooldown }
    /// 实时触发可以暂停，只有其他独立任务或路线录制会阻止独立任务启动。
    var soloTaskStartBlockReason: String? {
        if maps.isRecording { return "请先停止路线录制。" }
        if isSoloTaskRunning { return "请等待当前任务结束。" }
        return nil
    }
    var gameWindowIsForeground: Bool {
        guard operation == nil, !maps.isRecording, realtimeTask != nil || captureStarted || gameControlScheme == .faritone,
              captureConnection?.window.isGame != false,
              let app = realtimeApplication else { return false }
        return PlayCoverGame.isForeground(app)
    }

    var canUseAutoFightShortcut: Bool {
        guard autoFightRunning || soloTaskStartBlockReason == nil,
              captureConnection?.window.isGame != false, let app = gameApplication else { return false }
        return PlayCoverGame.isForeground(app)
    }

    private var storyRequested: Bool {
        guard storySettings.enabled(.enabled) else { return false }
        if let target = captureConnection { return storyRunRequested && target.window.isGame }
        return storyRunRequested || isAutoPicking
    }

    private var teleportRequested: Bool {
        quickTeleportRunRequested && quickTeleportSettings.enabled && captureConnection?.window.isGame != false
    }

    private var storyActive: Bool { gameControlScheme == .betterGI && storyRequested }
    private var quickTeleportActive: Bool { gameControlScheme == .betterGI && teleportRequested }
    private var wantsNativeInteractions: Bool { gameControlScheme == .faritone && (storyRequested || teleportRequested) }

    private var quickTeleportCanInput: Bool {
        teleportRequested && (!quickTeleportSettings.requiresHeldShortcut || storyShortcuts.isTeleportShortcutHeld)
    }

    private var mapMaskActive: Bool {
        mapMaskRunRequested && mapMask.enabled && captureConnection?.window.isGame != false
    }

    private var cooldownRequested: Bool {
        skillCooldownRunRequested && skillCooldownSettings.enabled && captureConnection?.window.isGame != false
    }

    private var skillCooldownActive: Bool { gameControlScheme == .betterGI && cooldownRequested }
    private var wantsNativeCooldown: Bool { gameControlScheme == .faritone && cooldownRequested }

    private var autoEatActive: Bool {
        gameControlScheme == .betterGI && autoEatRunRequested && autoEatSettings.enabled && captureConnection?.window.isGame != false
    }

    private var hasRealtimeTriggers: Bool {
        isAutoPicking || storyActive || quickTeleportActive || mapMaskActive || skillCooldownActive || autoEatActive
    }

    /// 启动时在后台预热 Vision 中文模型，避免第一次识别等待模型加载。
    init() {
        let savedInterval = UserDefaults.standard.integer(forKey: Self.triggerIntervalKey)
        if (1...Int(Int32.max)).contains(savedInterval) { triggerInterval = savedInterval }
        if let savedScheme = UserDefaults.standard.string(forKey: Self.gameControlSchemeKey),
           let scheme = GameControlScheme(rawValue: savedScheme) { gameControlScheme = scheme }
        let savedPickFrameRate = UserDefaults.standard.integer(forKey: Self.pickFrameRateKey)
        if Self.supportedPickFrameRates.contains(savedPickFrameRate) { pickFrameRate = savedPickFrameRate }
        if let savedEngine = UserDefaults.standard.string(forKey: Self.pickOCREngineKey),
           let engine = PickOCREngine(rawValue: savedEngine) { pickOCREngine = engine }
        linkedStartEnabled = UserDefaults.standard.bool(forKey: Self.linkedStartEnabledKey)
        storyRunRequested = gameControlScheme == .faritone && storySettings.enabled(.enabled)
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
        if storedAutoPickEnabled && gameControlScheme == .betterGI {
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
        if gameControlScheme == .betterGI { Task { await itemNameRecognizer.warmUp() } }
        storyShortcuts.attach(to: self)
        startGameAvailabilityMonitor()
    }

    func refreshPermissions() {
        hasGame = gameApplication != nil
        if gameControlScheme == .faritone {
            status = "Faritone 不使用截图识别。"
            return
        }
        let captureStatus = CGPreflightScreenCaptureAccess() ? "已授权" : "待授权"
        let inputStatus = CGPreflightPostEventAccess() ? "已授权" : "待授权"
        status = "屏幕录制\(captureStatus) · 辅助功能\(inputStatus)"
    }

    func cancel() {
        operation?.cancel()
        realtimeTask?.cancel()
        nativeInteractionTask?.cancel()
        nativeCooldownTask?.cancel()
        nativePickupTask?.cancel()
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

    /// 应用退出时释放 BetterFI 自己启动的 Faritone 中继。
    func shutdown() {
        cancel()
        faritoneRelay.stop()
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
            nativePickupTask?.cancel()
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
        if gameControlScheme == .betterGI { Task { await recognizer.warmUp(pickKey: autoPickKey) } }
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
        guard gameControlScheme == .betterGI else {
            showToast("Faritone 暂不能核实便携营养袋，自动吃药未启用。")
            return
        }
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
        if autoPickEnabled && gameControlScheme == .betterGI {
            Task { await recognizer.warmUp(pickKey: normalized) }
        }
    }

    /// 保存可用的轮询间隔，保留自动拾取成功后的专用延时。
    func setTriggerInterval(_ milliseconds: Int) {
        triggerInterval = min(max(1, milliseconds), Int(Int32.max))
        UserDefaults.standard.set(triggerInterval, forKey: Self.triggerIntervalKey)
    }

    func setGameControlScheme(_ scheme: GameControlScheme) {
        guard scheme != gameControlScheme else { return }
        // 任务持有启动时的会话，切换前必须先结束，避免旧任务继续处理画面。
        guard operation == nil else {
            showToast("请先停止当前任务，再切换控制游戏方案。")
            return
        }
        nativeStarted = false
        if scheme != .faritone { faritoneRelay.stop() }
        fishingStatus = ""
        if scheme == .faritone {
            pickNameBackgroundTask?.cancel()
            pickNameObservation = nil
            gameCaptureSource = nil
            frame = nil
            captureConnection = nil
            gameLogOverlay.detach()
        }
        mapMaskOverlay.hide()
        gameControlScheme = scheme
        UserDefaults.standard.set(scheme.rawValue, forKey: Self.gameControlSchemeKey)
        nativeInteractionTask?.cancel()
        nativeCooldownTask?.cancel()
        realtimeTask?.cancel()
        if scheme == .faritone { storyRunRequested = storySettings.enabled(.enabled) }
        if autoPickEnabled {
            autoPickRestorePending = true
            isAutoPicking = false
            nativePickupTask?.cancel()
        }
        updateStoryAudio()
        resumeRealtimeIfReady()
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

    /// 与其他独立任务共用互斥、实时任务暂停和退出恢复逻辑。
    func playInstrument() {
        guard let track = instrument.current, !instrument.running else { return }
        if let reason = soloTaskStartBlockReason { instrument.message = reason; return }
        let native = gameControlScheme == .faritone
        guard let app = native ? PlayCoverGame.running : gameApplication else {
            instrument.message = "请先启动原神并打开乐器。"
            return
        }
        instrument.running = true
        instrument.message = "正在准备「\(track.name)」…"
        run(in: app, allowWhilePicking: true) { app in
            do {
                if !native { try self.requireInputAccess() }
                if self.instrument.guided || !self.nativeBackground || self.instrument.autoEquip { try await self.prepareInput(in: app) }
                try await self.instrument.play(in: app, native: native, background: { self.nativeBackground })
            } catch is CancellationError {
                self.instrument.message = self.instrument.position > 0 ? "已暂停" : "已停止"
            } catch {
                Self.instrumentLogger.error("换装=\(self.instrument.autoEquip) 输出=\(self.instrument.preference.output, privacy: .public) 失败=\(error.localizedDescription, privacy: .public)")
                self.instrument.message = error.localizedDescription
                self.showToast(error.localizedDescription)
            }
        }
    }

    /// 只取消当前的自由演奏任务。
    func pauseInstrument(reset: Bool = false) {
        if instrument.running { operation?.cancel() }
        if reset {
            instrument.position = 0
            instrument.message = "已停止"
        }
    }

    /// 单曲与专辑临时接管实时触发的窗口，演奏结束后恢复实时触发。
    func startMusicGame(_ mode: MusicAlbumTask.Mode) {
        guard soloTaskStartBlockReason == nil else { return }
        let controlScheme = gameControlScheme
        let nativeMusic = controlScheme == .faritone
        guard nativeMusic || captureConnection?.window.isGame != false else {
            showToast("请在截图器中选择原神窗口，再启动自动千音雅集。")
            return
        }
        guard let app = nativeMusic ? PlayCoverGame.running : gameApplication else {
            hasGame = false
            showToast(captureStarted ? "所选原神窗口已退出，请重新连接截图器。" : "请先启动原神，再开始自动演奏。")
            return
        }
        let windowID = captureConnection?.window.id
        let difficulty = musicAlbumSettings.difficulty
        let mustCanorus = musicAlbumSettings.mustCanorus
        dismissToast()
        run(in: app, allowWhilePicking: true, music: mode) { app in
            if !nativeMusic {
                try self.requireScreenAccess()
                try self.requireInputAccess()
                try await self.prepareInput(in: app)
            }
            try await MusicAlbumTask.run(mode, in: app, windowID: windowID, difficulty: difficulty,
                                         mustCanorus: mustCanorus, controlScheme: controlScheme,
                                         background: { self.nativeBackground }) {
                self.status = $0
            }
        }
    }

    /// 仅停止对应的演奏，保留其他实时触发的运行请求。
    func stopMusicGame(_ mode: MusicAlbumTask.Mode) {
        guard musicMode == mode else { return }
        operation?.cancel()
    }

    /// 按启动时的方案选择独立入口，原生任务不创建截图会话、识别器或模拟按键。
    func toggleFishing() {
        if fishingRunning {
            operation?.cancel()
            return
        }
        guard soloTaskStartBlockReason == nil else { return }
        reportFishing("正在检查原神窗口…")
        guard captureConnection?.window.isGame != false else {
            reportFishing("请在截图器中选择原神窗口，再启动自动钓鱼。")
            return
        }
        guard let app = gameApplication else {
            reportFishing("请先启动原神，再开始自动钓鱼。")
            return
        }
        let settings = fishingSettings
        let bait = faritoneBait
        let windowID = captureConnection?.window.id
        let native = gameControlScheme == .faritone
        dismissToast()
        run(in: app, allowWhilePicking: true, fishing: true) { app in
            if native {
                self.reportFishing("等待原神切到前台…")
                try await self.prepareInput(in: app)
                self.reportFishing("正在通过 Faritone 核对钓鱼选项…")
                let result = try await FaritoneRouteTelemetry().runFishing(expectedPID: app.processIdentifier,
                    bait: bait, settings: settings, check: {
                        guard PlayCoverGame.isForeground(app) else { throw MapRouteError("原神已失焦，已停止钓鱼交互。") }
                    }, report: { self.reportFishing($0) })
                self.reportFishing(result)
                return
            }
            self.reportFishing("正在检查屏幕录制和输入权限…")
            try self.requireScreenAccess()
            try self.requireInputAccess()
            self.reportFishing("等待原神切到前台…")
            try await self.prepareInput(in: app)
            self.reportFishing("正在等待原神窗口位置、尺寸和截图稳定…")
            let game = try await MapGameSession.prepareFishing(app: app, windowID: windowID)
            let worker = MapRecognitionWorker(scene: .teyvat, method: "SIFT")
            do {
                let task = MapFishingTask(game: game, worker: worker) { self.reportFishing($0) }
                try await task.runSolo(settings)
                self.reportFishing("单个鱼塘钓鱼任务结束。")
            } catch {
                await worker.close()
                throw error
            }
            await worker.close()
        }
    }

    /// 由独立任务卡片启停。与路线、演奏、实时触发沿用同一任务槽。
    func toggleAutoFight() {
        toggleAutoFight(using: autoFightSettings.strategy)
    }

    func toggleAutoComboFight() {
        toggleAutoFight(using: CombatStrategyLibrary.autoCombo)
    }

    private func toggleAutoFight(using reference: String) {
        if autoFightRunning {
            operation?.cancel()
            return
        }
        guard soloTaskStartBlockReason == nil else { return }
        guard captureConnection?.window.isGame != false else {
            showToast("请在截图器中选择原神窗口，再启动自动战斗。")
            return
        }
        guard let app = gameApplication else {
            showToast("请先启动原神，再开始自动战斗。")
            return
        }
        let scheme = gameControlScheme
        let combo = comboPlan
        var options = autoFightSettings.options
        options.pickDuringCombat = autoPickEnabled
        let windowID = captureConnection?.window.id
        dismissToast()
        run(in: app, allowWhilePicking: true, autoFight: true, autoCombo: reference == CombatStrategyLibrary.autoCombo) { app in
            let candidates = try CombatStrategyLibrary.candidates(for: reference, combo: combo)
            let game: MapGameSession
            if scheme == .faritone {
                game = try await self.prepareMapGame(app)
            } else {
                try self.requireScreenAccess()
                try self.requireInputAccess()
                try await self.prepareInput(in: app)
                game = try await MapGameSession(app: app, windowID: windowID)
            }
            let worker = MapRecognitionWorker(scene: .teyvat, method: "SIFT", scheme: scheme)
            do {
                let task = AutoFightTask(game: game, worker: worker, status: { self.status = $0 }, nativePick: {
                    try await self.pickUsingFaritone($0, waitForChange: false)
                }) { image in
                    try await self.pickDuringTask(image, game: game)
                }
                do {
                    try await task.run(candidates, autoMatch: CombatStrategyLibrary.isAutomatic(reference), options: options)
                } catch {
                    try await task.recoverWithoutWaypoint(from: error, scene: .teyvat)
                }
                await worker.close()
            } catch {
                await worker.close()
                throw error
            }
        }
    }

    func toggleAutoComboBuild() {
        if comboBuildRunning {
            operation?.cancel()
            return
        }
        guard soloTaskStartBlockReason == nil else { return }
        guard captureConnection?.window.isGame != false, let app = gameApplication else {
            showToast("请先启动原神并选择正确的游戏窗口，再构建自动连招。")
            return
        }
        let windowID = captureConnection?.window.id
        let scheme = gameControlScheme
        let settings = autoComboSettings.snapshot
        let manualTeam = autoFightSettings.teamNames
        dismissToast()
        run(in: app, allowWhilePicking: true, comboBuild: true) { app in
            let game: MapGameSession
            if scheme == .faritone {
                game = try await self.prepareMapGame(app)
            } else {
                try self.requireScreenAccess()
                try await self.prepareInput(in: app)
                game = try await MapGameSession(app: app, windowID: windowID)
            }
            let worker = MapRecognitionWorker(scene: .teyvat, method: "SIFT", scheme: scheme)
            let party: [String]
            let profiles: AutoComboPlanner.Profiles
            do {
                self.status = "自动连招 · 正在读取队伍"
                party = try await AutoFightTask(game: game, worker: worker, status: { self.status = $0 })
                    .recognizedParty(override: manualTeam)
                profiles = try await worker.comboProfiles(for: party)
                await worker.close()
            } catch {
                await worker.close()
                throw error
            }
            self.status = "自动连招 · 等待所选模型生成行为树"
            let plan = try await AutoComboPlanner.build(party: party, profiles: profiles, using: settings)
            try Task.checkCancellation()
            self.comboPlan = plan
            self.status = "自动连招 · 已构建 \(party.joined(separator: "、")) 的行为树"
            self.showToast("连招行为树已构建，可以启动自动连招。")
        }
    }

    func fetchAutoComboModels() {
        comboModelRequest?.cancel()
        let configuration = autoComboSettings.snapshot
        comboModelRequest = Task {
            do {
                let gateway: String?
                if configuration.provider == .fishRelief {
                    let worker = MapRecognitionWorker(scene: .teyvat, method: "SIFT", scheme: gameControlScheme)
                    do {
                        gateway = try await worker.comboProfiles(for: ["香菱"]).endpoint
                        await worker.close()
                    } catch {
                        await worker.close()
                        throw error
                    }
                } else {
                    gateway = nil
                }
                let models = try await AutoComboPlanner.models(using: configuration, gateway: gateway)
                try Task.checkCancellation()
                let current = autoComboSettings.snapshot
                guard current.provider == configuration.provider, current.endpoint == configuration.endpoint else { return }
                autoComboSettings.models = models
                showToast(models.isEmpty ? "服务端未返回模型。" : "已读取 \(models.count) 个模型。")
            } catch {
                if !Task.isCancelled { showToast(error.localizedDescription) }
            }
        }
    }

    /// 实时触发共用一条窗口流，地图传送和剧情可以独占当前画面。
    private func startRealtime(in app: NSRunningApplication) {
        guard gameControlScheme == .betterGI else { return }
        let story = AutoStoryTrigger(settings: storySettings, audio: storyAudio)
        let quickTeleport = QuickTeleportTrigger(settings: quickTeleportSettings)
        let mapMaskTrigger = MapMaskTrigger(model: mapMask, overlay: mapMaskOverlay)
        let skillCooldown = SkillCooldownTrigger(settings: skillCooldownSettings, overlay: skillCooldownOverlay)
        let autoEat = AutoEatTrigger()
        skillCooldownTrigger = skillCooldown
        isAutoPicking = wantsVisualPickup
        if isAutoPicking { autoPickRestorePending = false }
        interactionCount = 0
        realtimeTask = Task {
            do {
                try Task.checkCancellation()
                try requireScreenAccess()
                if isAutoPicking || storyActive || quickTeleportActive || (autoEatActive && gameControlScheme == .betterGI) {
                    try requireInputAccess()
                }
                try await runRealtime(in: app, story: story, quickTeleport: quickTeleport,
                                      mapMask: mapMaskTrigger, skillCooldown: skillCooldown, autoEat: autoEat)
            } catch is CancellationError {
                // 停止截图或进入独立任务时保留调用方设置的状态。
            } catch {
                if !app.isTerminated {
                    status = error.localizedDescription
                    if gameControlScheme == .betterGI {
                        storyRunRequested = false
                        quickTeleportRunRequested = false
                    }
                    mapMaskRunRequested = false
                    if gameControlScheme == .betterGI { skillCooldownRunRequested = false }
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

        while gameControlScheme == .betterGI, !app.isTerminated, !maps.isRecording, hasRealtimeTriggers {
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
            let controlScheme = gameControlScheme
            let picking = isAutoPicking
            let pickKey = autoPickKey
            if (picking || runStory || runTeleport || (runAutoEat && controlScheme == .betterGI)),
               !CGPreflightPostEventAccess() { try requireInputAccess() }
            let isCurrent: @MainActor () -> Bool = {
                !Task.isCancelled && PlayCoverGame.isForeground(app) && self.preferredGameWindowID == preferredID
                    && self.autoPickKey == pickKey && self.storyActive == runStory
                    && self.isAutoPicking == picking && self.quickTeleportActive == runTeleport
                    && self.mapMaskActive == runMapMask && self.skillCooldownActive == runSkillCooldown
                    && self.autoEatActive == runAutoEat && self.gameControlScheme == controlScheme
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
                    if runSkillCooldown && controlScheme == .betterGI {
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
                                return true
                            }
                        } catch {
                            try Task.checkCancellation()
                            if canConsume() { self.status = "自动吃药暂时无法运行：\(error.localizedDescription)" }
                        }
                    }
                }

                let observeOverlays: @MainActor (PickFrameStream.Frame, @escaping @MainActor () -> Bool) -> Void = { frame, canObserve in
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
        if gameControlScheme == .faritone {
            gameAvailability = .ready
            gameCaptureSource = nil
        } else if realtimeTask != nil, cachedGameCaptureSource(in: app) != nil {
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

    private var wantsVisualPickup: Bool {
        gameControlScheme == .betterGI && autoPickEnabled && autoPickRestorePending
            && gameAvailability == .ready && nativePickupTask == nil
    }

    private func resumeRealtimeIfReady() {
        if !wantsNativeInteractions { nativeInteractionTask?.cancel() }
        if !wantsNativeCooldown { nativeCooldownTask?.cancel() }
        guard operation == nil, !maps.isRecording, let app = realtimeApplication else { return }
        if wantsNativeCooldown, nativeCooldownTask == nil { startNativeCooldown(in: app) }
        if wantsNativeInteractions, nativeInteractionTask == nil, realtimeTask?.isCancelled != true {
            startNativeInteractions(in: app)
        }
        if gameControlScheme == .betterGI && nativeInteractionTask != nil { return }
        if gameControlScheme == .faritone, autoPickEnabled, autoPickRestorePending, nativePickupTask == nil {
            startNativePickup(in: app)
        }
        if gameControlScheme == .faritone {
            if mapMaskActive, realtimeTask == nil { startNativeMapMask(in: app) }
            return
        }
        let wantsTeleport = quickTeleportActive && gameAvailability == .ready
        let wantsMapMask = mapMaskActive && gameAvailability == .ready
        let wantsSkillCooldown = skillCooldownActive && gameAvailability == .ready
        let wantsAutoEat = autoEatActive && gameAvailability == .ready
        guard storyActive || wantsVisualPickup || wantsTeleport || wantsMapMask || wantsSkillCooldown
                || wantsAutoEat else { return }
        if let realtimeTask {
            if wantsVisualPickup, !realtimeTask.isCancelled {
                isAutoPicking = true
                autoPickRestorePending = false
            }
            return
        }
        startRealtime(in: app)
    }

    /// 原生地图遮罩只读窗口几何与 map.view，缺少投影时隐藏点位。
    private func startNativeMapMask(in app: NSRunningApplication) {
        realtimeTask = Task { [weak self] in
            guard let self else { return }
            let client = FaritoneRouteTelemetry()
            let pid = app.processIdentifier
            let current: @MainActor () -> Bool = { [weak self] in
                guard let self else { return false }
                return self.gameControlScheme == .faritone && self.mapMaskActive && self.operation == nil
                    && !self.maps.isRecording && !app.isTerminated && self.realtimeApplication?.processIdentifier == pid
            }
            var unavailable = false
            while !Task.isCancelled && current() {
                guard PlayCoverGame.isForeground(app), !mapMask.points.isEmpty,
                      let window = MapGameSession.routeWindow(pid: pid, selected: preferredGameWindowID) else {
                    mapMaskOverlay.hide()
                    try? await Task.sleep(for: .milliseconds(200))
                    continue
                }
                do {
                    let view = try await client.mapView(expectedPID: pid)
                    guard !Task.isCancelled, current() else { break }
                    if view == nil && !unavailable { status = "Faritone 暂无地图投影，已隐藏地图点位。" }
                    unavailable = view == nil
                    mapMaskOverlay.renderNative(view, app: app, windowID: window.id, size: window.size, isCurrent: current)
                } catch {
                    guard !Task.isCancelled, current() else { break }
                    mapMaskOverlay.hide()
                    if !unavailable { status = "Faritone 地图遮罩：" + error.localizedDescription }
                    unavailable = true
                }
                try? await Task.sleep(for: .milliseconds(unavailable ? 750 : 75))
            }
            mapMaskOverlay.hide()
            await client.close()
            realtimeTask = nil
            resumeRealtimeIfReady()
        }
    }

    private func startNativeCooldown(in app: NSRunningApplication) {
        nativeCooldownTask = Task { [weak self] in
            guard let self else { return }
            defer {
                nativeCooldownTask = nil
                if wantsNativeCooldown && !app.isTerminated { resumeRealtimeIfReady() }
            }
            @MainActor func current() -> Bool {
                !Task.isCancelled && wantsNativeCooldown && !app.isTerminated && operation == nil && !maps.isRecording
                    && realtimeApplication?.processIdentifier == app.processIdentifier
            }
            var lastIssue: String?
            while current() {
                guard PlayCoverGame.isForeground(app) else {
                    try? await Task.sleep(for: .milliseconds(120))
                    continue
                }
                let client = FaritoneRouteTelemetry()
                do {
                    try await client.connectAvatar(expectedPID: app.processIdentifier, stream: true)
                    try await client.requireHUDLabels()
                    var visible = false
                    var sequence: UInt64?
                    while current() && PlayCoverGame.isForeground(app) {
                        let sample = try await client.latestAvatar()
                        guard current(), PlayCoverGame.isForeground(app) else { break }
                        if let sample, sequence != sample.seq {
                            sequence = sample.seq
                            let labels = skillCooldownSettings.gameLabels(for: sample)
                            if !labels.isEmpty {
                                visible = try await client.showLabels(labels) != nil
                            } else if visible {
                                try await client.clearLabel()
                                visible = false
                            }
                        }
                        lastIssue = nil
                        try await Task.sleep(for: .milliseconds(32))
                    }
                } catch {
                    if current(), lastIssue != error.localizedDescription {
                        lastIssue = error.localizedDescription
                        status = "Faritone 游戏内冷却提示：\(error.localizedDescription)"
                    }
                }
                await client.close()
                if current(), lastIssue != nil { try? await Task.sleep(for: .seconds(1)) }
            }
        }
    }

    private func startNativeInteractions(in app: NSRunningApplication) {
        nativeInteractionTask = Task { [weak self] in
            guard let self else { return }
            defer {
                nativeInteractionTask = nil
                storyAudio.report("当前没有等待选项")
                resumeRealtimeIfReady()
            }
            @MainActor func current() -> Bool {
                !Task.isCancelled && wantsNativeInteractions && operation == nil && !maps.isRecording && !app.isTerminated
                    && realtimeApplication?.processIdentifier == app.processIdentifier
            }
            var lastIssue: String?
            while current() {
                let client = FaritoneRouteTelemetry()
                do {
                    let supportsBackground = try await client.startInteractions(expectedPID: app.processIdentifier)
                    var configured: FaritoneInteractionRules?
                    var voice = FaritoneVoiceGate()
                    while current() {
                        let rules = FaritoneInteractionRules(story: storyRequested, teleport: teleportRequested,
                                                            settings: storySettings, map: quickTeleportSettings)
                        if configured != rules {
                            try await client.configureInteractions(rules)
                            guard current() else { break }
                            configured = rules
                            voice = FaritoneVoiceGate()
                            lastIssue = nil
                            let names = [rules.story ? "自动剧情" : nil, rules.teleport ? "快速传送" : nil].compactMap { $0 }
                            status = "Faritone 已接入\(names.joined(separator: "、"))。"
                            continue
                        }
                        let background = !PlayCoverGame.isForeground(app)
                        if background && !(nativeBackground && rules.story && supportsBackground) {
                            if nativeBackground && rules.story && !supportsBackground {
                                status = "当前 Faritone 不支持后台剧情，请更新插件并重启原神。"
                            }
                            voice = FaritoneVoiceGate()
                            try await Task.sleep(for: .milliseconds(100))
                            continue
                        }
                        let permission = voice.permission(audio: storyAudio, maximum: storySettings.duration(.voiceTimeout))
                        let result = try await client.interact(teleport: !background && quickTeleportCanInput,
                                                               voice: permission, background: background)
                        guard current() else { break }
                        voice.observe(result, audio: storyAudio)
                        if let message = result.message { status = message }
                        try await Task.sleep(for: .milliseconds(40))
                    }
                } catch {
                    if current(), lastIssue != error.localizedDescription {
                        lastIssue = error.localizedDescription
                        status = "Faritone 实时交互：\(error.localizedDescription)"
                    }
                }
                await client.close()
                if current() { try? await Task.sleep(for: .seconds(1)) }
            }
        }
    }

    private func startNativePickup(in app: NSRunningApplication) {
        autoPickRestorePending = false
        nativePickupTask = Task { [weak self] in
            defer {
                self?.nativePickupTask = nil
                if let self, app.isTerminated, !Task.isCancelled { self.autoPickRestorePending = self.autoPickEnabled }
                if self?.autoPickRestorePending == true { self?.resumeRealtimeIfReady() }
            }
            var lastError: String?
            while !Task.isCancelled, !app.isTerminated {
                let client = FaritoneRouteTelemetry()
                do {
                    try await client.startPickup(expectedPID: app.processIdentifier)
                    while !Task.isCancelled, !app.isTerminated, let self {
                        if PlayCoverGame.isForeground(app) {
                            _ = try await self.pickUsingFaritone(client, waitForChange: true)
                            try await Task.sleep(for: .milliseconds(10))
                        } else {
                            try await Task.sleep(for: .milliseconds(100))
                        }
                        lastError = nil
                    }
                } catch is CancellationError {
                    await client.close()
                    return
                } catch {
                    if Task.isCancelled { await client.close(); return }
                    let message = "Faritone 自动拾取：\(error.localizedDescription)"
                    if lastError != message { self?.status = message; lastError = message }
                }
                await client.close()
                if app.isTerminated { return }
                do { try await Task.sleep(for: .seconds(1)) }
                catch { return }
            }
        }
    }

    /// 诊断独立取音。正常语音等待只在剧情触发已启用时采样。
    private func updateStoryAudio() {
        let diagnostics = storySettings.enabled(.diagnostics)
        let waiting = storyRequested && operation == nil && storySettings.enabled(.waitForVoice)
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

    /// 保留启动页的启停语义，原生模式下无需屏幕录制权限。
    private func startNativeTriggers() {
        let relayWarning = faritoneRelay.start()
        nativeStarted = true
        storyRunRequested = storySettings.enabled(.enabled)
        quickTeleportRunRequested = quickTeleportSettings.enabled
        mapMaskRunRequested = mapMask.enabled
        skillCooldownRunRequested = skillCooldownSettings.enabled
        autoPickRestorePending = autoPickEnabled && nativePickupTask == nil
        status = relayWarning ?? "已选择 Faritone，仅使用原生接口。"
        updateStoryAudio()
        resumeRealtimeIfReady()
    }

    private func connectCapture(in app: NSRunningApplication) {
        if gameControlScheme == .faritone { startNativeTriggers(); return }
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
                try Task.checkCancellation()
                if gameControlScheme == .faritone {
                    startNativeTriggers()
                } else {
                    self.status = "原神已启动，正在等待游戏窗口…"
                    try self.requireScreenAccess()
                    let source = try await self.waitForCaptureWindow(processID: app.processIdentifier)
                    try await self.connectCapture(to: source, app: app)
                }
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
        guard gameControlScheme == .betterGI else { throw CancellationError() }
        let image = try await source.screenshot()
        try Task.checkCancellation()
        guard !app.isTerminated else { throw PlayCoverGame.failure("所选窗口的应用已退出。") }
        guard gameControlScheme == .betterGI else { throw CancellationError() }
        if manual, !canStartCapture {
            throw PlayCoverGame.failure("请先停止当前截图器或任务，再连接所选窗口。")
        }
        captureConnection = (source.target, app)
        if gameLogOverlayEnabled, source.target.isGame { gameLogOverlay.attach(to: app, windowID: source.windowID) }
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
        nativeStarted = false
        cancel()
        dismissToast()
        captureConnection = nil
        gameLogOverlay.detach()
        gameCaptureSource = nil
        updateStoryAudio()
        hasGame = PlayCoverGame.running != nil
        status = "截图器已停止。"
    }

    func testMapKey() {
        run { app in
            if self.gameControlScheme == .faritone {
                try await self.prepareInput(in: app)
                guard self.gameControlScheme == .faritone else { return }
                let opened = try await FaritoneRouteTelemetry().toggleMap(expectedPID: app.processIdentifier)
                self.status = opened ? "Faritone 已确认打开大地图。" : "Faritone 已确认关闭地图并回到主界面。"
                return
            }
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
            if self.gameControlScheme == .faritone {
                try await self.prepareInput(in: app)
                let picked = try await self.pickDuringNativeTask(expectedPID: app.processIdentifier, wait: true)
                self.status = picked ? "Faritone 已提交拾取交互：\(self.lastItemName)" : "Faritone 本次未提交拾取交互。"
                return
            }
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
            guard self.gameControlScheme == .betterGI else { return }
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
        if let reason = soloTaskStartBlockReason {
            showToast(reason)
            return
        }
        let options = maps.options
        do {
            try MapRouteActions.validate(route, options: options)
        } catch {
            showToast(error.localizedDescription)
            return
        }
        run(allowWhilePicking: true) { app in
            Self.routeLogger.notice("开始准备路线 \(route.name, privacy: .public)，原神 PID \(app.processIdentifier)。")
            var prepared = false
            do {
                let game = try await self.prepareMapGame(app)
                prepared = true
                try await self.executeRoute(route, options: options, game: game)
            } catch is CancellationError {
                Self.routeLogger.notice("路线已取消：\(route.name, privacy: .public)。")
                throw CancellationError()
            } catch {
                Self.routeLogger.error("路线停止：\(route.name, privacy: .public)，\(error.localizedDescription, privacy: .public)")
                if !prepared {
                    try? self.maps.appendRun(route, account: options.account, succeeded: false,
                                             detail: "路线启动失败：\(error.localizedDescription)")
                }
                self.showToast(error.localizedDescription)
                throw error
            }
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
                        try await self.executeRoute(MapRouteLibrary.read(url), options: options, game: game, combat: group.combat)
                    case .script:
                        try await self.executeMapScript(url, options: options, game: game, combat: group.combat)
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

    private func executeMapScript(_ url: URL, options: MapRouteOptions, game: MapGameSession,
                                  combat: MapDispatchGroup.Combat? = nil) async throws {
        var fight = combatConfiguration(combat)
        fight.options.pickDuringCombat = options.autoPick || autoPickEnabled
        let gameAPI = MapScriptGameAPI(game: game, controlScheme: gameControlScheme, fightReference: fight.reference,
                                       fightOptions: fight.options, combo: comboPlan, nativePick: {
            try await self.pickUsingFaritone($0, waitForChange: false)
        }) {
            self.status = $0
        } pick: { image in
            try await self.pickDuringTask(image, game: game)
        }
        do {
            try await MapScriptProcess.run(url, gameAPI: gameAPI) { route in
                try await self.executeRoute(route, options: options, game: game, combat: combat)
            } status: { message in
                self.status = message
            }
            await gameAPI.close()
        } catch {
            await gameAPI.close()
            throw error
        }
    }

    private func combatConfiguration(_ override: MapDispatchGroup.Combat?) -> (reference: String, options: AutoFightTask.Options) {
        (override?.strategy ?? autoFightSettings.strategy, autoFightSettings.options(for: override))
    }

    /// 定位或录制路径点，由用户决定何时采点。
    func locateRoutePoint(append: Bool) {
        let forEditor = maps.onRecorded != nil
        let mapName = forEditor ? UserDefaults.standard.string(forKey: "MapPathing.RecordMapName") ?? "Teyvat" : maps.route.mapName
        guard let scene = MapRouteScene(rawValue: mapName) else {
            status = "当前路线使用未知的地图。"
            return
        }
        let method = maps.route.matchingMethod
        run { app in
            let position: MapPlayerPosition
            if self.gameControlScheme == .faritone {
                self.status = "正在读取 Faritone 位置…"
                position = try await FaritoneRouteTelemetry().readPosition(expectedPID: app.processIdentifier, scene: scene)
                guard !app.isTerminated, self.gameControlScheme == .faritone,
                      (forEditor ? self.maps.onRecorded != nil : self.maps.route.mapName == scene.rawValue) else { throw CancellationError() }
            } else {
                let windowID = self.captureConnection?.window.id
                try self.requireScreenAccess()
                try await self.prepareInput(in: app)
                let game = try await MapGameSession(app: app, windowID: windowID)
                let worker = MapRecognitionWorker(scene: scene, method: method)
                self.status = "正在定位小地图…"
                do {
                    let image = try await game.capture()
                    guard let result = try await worker.recognize(MapPlayerPosition?.self, command: .locate, image: image) else {
                        throw MapRouteError("未识别到位置。请确认地图场景与小地图方向设置。")
                    }
                    position = result
                } catch {
                    await worker.close()
                    throw error
                }
                await worker.close()
            }
            try Task.checkCancellation()
            self.maps.record(position, append: append)
            let coordinates = "\(position.x.formatted(.number.precision(.fractionLength(1)))), \(position.y.formatted(.number.precision(.fractionLength(1))))"
            self.status = append ? "已记录路径点 \(coordinates)。" : "当前位置 \(coordinates)。"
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
        if gameControlScheme == .faritone {
            // 独立战斗、建树和脚本可以直接启动，不顺带开启实时触发器。
            if let warning = faritoneRelay.start() { throw MapRouteError(warning) }
        } else {
            try requireScreenAccess()
            try requireInputAccess()
        }
        try await prepareInput(in: app)
        status = "正在等待原神窗口稳定…"
        let game = try await MapGameSession.prepareRoute(app: app, windowID: windowID, nativeAvatars: gameControlScheme == .faritone)
        if gameLogOverlayEnabled {
            gameLogOverlay.attach(to: app, windowID: game.targetWindowID)
            gameLogOverlay.append(status)
        }
        return game
    }

    private func executeRoute(_ route: MapRoute, options: MapRouteOptions, game: MapGameSession,
                              combat: MapDispatchGroup.Combat? = nil) async throws {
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
        let fight = combatConfiguration(combat)
        maps.runningRoute = route
        defer { maps.runningRoute = nil }
        let names = options.autoPick ? route.pickupNames(known: pickNameRules?.whitelist ?? []) : []
        let routeFilter = PickNameFilter(enabled: true, mode: .whitelist, rules: pickNameRules, routeNames: names)
        let pickupNames = (routeFilter.routeNames ?? []).sorted()
        guard pickupNames.count <= 32 else { throw MapRouteError("单条路线的拾取名单最多支持 32 种物品。") }
        let executor = MapRouteExecutor(game: game, scene: scene, method: route.matchingMethod, options: options,
                                        controlScheme: gameControlScheme, pickupNames: pickupNames,
                                        fightReference: fight.reference, fightOptions: fight.options, combo: comboPlan) {
            self.status = $0
        } pick: { image in
            guard !pickupNames.isEmpty else { return false }
            return try await self.pickDuringTask(image, game: game, routeFilter: routeFilter)
        } nativePick: { telemetry, waitForChange in
            guard !pickupNames.isEmpty, game.isFocused else { return false }
            return try await self.pickUsingFaritone(telemetry, waitForChange: waitForChange, routeFilter: routeFilter)
        } nativeCurrent: {
            self.gameControlScheme == .faritone
        }
        do {
            try await executor.run(route)
            try Task.checkCancellation()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try maps.appendRun(route, account: options.account, succeeded: false, detail: error.localizedDescription)
            throw error
        }
        try maps.appendRun(route, account: options.account, succeeded: true, detail: "路线已完成。")
        status = "路线「\(route.name)」已完成。"
    }

    private func pickDuringTask(_ image: CGImage, game: MapGameSession, routeFilter: PickNameFilter? = nil) async throws -> Bool {
        let route = routeFilter != nil
        try Task.checkCancellation()
        if gameControlScheme == .faritone {
            guard !route, game.isFocused else { return false }
            return try await pickDuringNativeTask(expectedPID: game.processIdentifier, wait: false)
        }
        let pickKey = autoPickKey
        frame = image
        let prompt = try await recognizer.detect(in: image, pickKey: pickKey)
        guard prompt.detected, !prompt.isTransitioning else { return false }
        let decision = try await evaluatePick(match: prompt, in: image, pickKey: pickKey, ocrEngine: pickOCREngine, routeFilter: routeFilter)
        guard gameControlScheme == .betterGI, decision.shouldPick, pickKey == autoPickKey else { return false }
        try Task.checkCancellation()
        if route { try game.checkRouteInput() }
        else { try game.checkCombatInput() }
        try await game.key(autoPickKeyCode, route ? .milliseconds(55) : .milliseconds(10))
        return true
    }

    private func pickDuringNativeTask(expectedPID: Int32, wait: Bool) async throws -> Bool {
        if let taskPickupClient { return try await pickUsingFaritone(taskPickupClient, waitForChange: wait) }
        let client = FaritoneRouteTelemetry()
        try await client.startPickup(expectedPID: expectedPID)
        taskPickupClient = client
        return try await pickUsingFaritone(client, waitForChange: wait)
    }

    private func pickUsingFaritone(_ client: FaritoneRouteTelemetry, waitForChange: Bool, routeFilter: PickNameFilter? = nil) async throws -> Bool {
        guard gameControlScheme == .faritone else { return false }
        guard routeFilter != nil || pickNameRules != nil else { throw PlayCoverGame.failure("内置拾取名单缺失，已停止原生拾取。") }
        let revision = pickupRulesRevision
        let options = try await client.pickupOptions(wait: waitForChange, rules: revision)
        try Task.checkCancellation()
        guard revision == pickupRulesRevision, gameControlScheme == .faritone,
              let app = gameApplication, PlayCoverGame.isForeground(app),
              let option = options.first(where: { (routeFilter ?? nameFilter).decideNative($0.name).shouldPick }),
              try await client.take(option, expectedPID: app.processIdentifier) else { return false }
        try Task.checkCancellation()
        guard gameControlScheme == .faritone, revision == pickupRulesRevision else { return false }
        reportNativePickup(option.name)
        return true
    }

    private func reportNativePickup(_ name: String) {
        lastItemName = name
        lastPickDecision = "拾取：\(name)"
        Self.pickLogger.info("Faritone 拾取：\(name, privacy: .public)")
        if gameLogOverlayEnabled { gameLogOverlay.append("拾取：\(name)") }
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
        pickupRulesRevision &+= 1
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
                              retryPaddle: Bool = true, prefetchedName: ItemNameResult? = nil,
                              routeFilter: PickNameFilter? = nil) async throws -> PickDecision {
        let filter = routeFilter ?? nameFilter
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
        let decision = (routeFilter ?? nameFilter).decide(name, isExcludedIcon: match.isExcludedIcon)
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
        guard gameControlScheme == .betterGI, !app.isTerminated, preferredID == preferredGameWindowID else { return nil }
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

    private func run(allowWhilePicking: Bool = false,
                     _ action: @escaping @MainActor (NSRunningApplication) async throws -> Void) {
        guard !isSoloTaskRunning, allowWhilePicking || !isAutoPicking else { return }
        guard let app = gameApplication else {
            hasGame = false
            status = captureStarted ? "所选应用已退出，请停止截图器并重新连接。"
                : "请先用 PlayCover 启动原神，再试一次。"
            return
        }
        run(in: app, allowWhilePicking: allowWhilePicking, action)
    }

    /// 共享已经定位到目标应用的任务生命周期与取消入口。
    private func run(in app: NSRunningApplication, allowWhilePicking: Bool = false, music: MusicAlbumTask.Mode? = nil,
                     fishing: Bool = false, autoFight: Bool = false, autoCombo: Bool = false, comboBuild: Bool = false,
                     _ action: @escaping @MainActor (NSRunningApplication) async throws -> Void) {
        guard operation == nil, allowWhilePicking || !isAutoPicking else { return }
        let endingRealtime = realtimeTask
        let endingInteractions = nativeInteractionTask
        let endingCooldown = nativeCooldownTask
        let endingNativePickup = nativePickupTask
        if isAutoPicking { autoPickRestorePending = true }
        if endingNativePickup != nil { autoPickRestorePending = autoPickEnabled }
        endingRealtime?.cancel()
        endingInteractions?.cancel()
        endingCooldown?.cancel()
        endingNativePickup?.cancel()
        mapMaskOverlay.hide()
        skillCooldownTrigger?.reset()
        hasGame = true
        status = "正在处理…"
        musicMode = music
        fishingRunning = fishing
        autoFightRunning = autoFight
        autoComboRunning = autoCombo
        comboBuildRunning = comboBuild
        operation = Task {
            await endingRealtime?.value
            await endingInteractions?.value
            await endingCooldown?.value
            await endingNativePickup?.value
            do {
                try Task.checkCancellation()
                try await action(app)
            } catch is CancellationError {
                status = "操作已取消。"
                if fishing { reportFishing("钓鱼已取消。") }
            } catch {
                if fishing { reportFishing("钓鱼停止 · " + error.localizedDescription) }
                if music != nil { status = error.localizedDescription }
                if music != nil || fishing || autoFight || comboBuild { showToast(error.localizedDescription) }
                else { status = error.localizedDescription }
            }
            await taskPickupClient?.close()
            taskPickupClient = nil
            await recognizer.close()
            musicMode = nil
            instrument.running = false
            fishingRunning = false
            autoFightRunning = false
            autoComboRunning = false
            comboBuildRunning = false
            operation = nil
            if captureConnection?.window.isGame != true { gameLogOverlay.detach() }
            resumeRealtimeIfReady()
        }
    }

    private func requireScreenAccess() throws {
        guard gameControlScheme == .betterGI else { throw MapRouteError("Faritone 模式不使用截图识别。") }
        try PlayCoverGame.requireScreenAccess()
    }

    private func requireInputAccess() throws {
        guard CGPreflightPostEventAccess() || CGRequestPostEventAccess() else {
            throw PlayCoverGame.failure("请在「隐私与安全性 → 辅助功能」授权 BetterFI，再试一次。")
        }
    }
}
