import AppKit
import Carbon.HIToolbox
import Observation

/// 管理截图、单次操作和前台自动拾取，保证同一时间只有一个任务运行。
@MainActor
@Observable
final class GameProbeModel {
    private(set) var status = "正在检查连接…"
    private(set) var frame: CGImage?
    private(set) var hasGame = false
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
    /// 输入停止 300 ms 后落盘，避免连续按键触发大量磁盘写入。
    @ObservationIgnored private var filterSaveTask: Task<Void, Never>?
    private let recognizer = PickPromptRecognizer()
    private let itemNameRecognizer = ItemNameRecognizer()
    private let pickNameRules = Bundle.main.resourceURL.flatMap { try? PickNameRules(resources: $0) }
    var isBusy: Bool { operation != nil }

    /// 启动时在后台预热 Vision 中文模型，避免第一次识别等待模型加载。
    init() {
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
    }

    func refreshPermissions() {
        hasGame = PlayCoverGame.running != nil
        let captureStatus = CGPreflightScreenCaptureAccess() ? "已授权" : "待授权"
        let inputStatus = CGPreflightPostEventAccess() ? "已授权" : "待授权"
        status = "屏幕录制\(captureStatus) · 辅助功能\(inputStatus)"
    }

    func cancel() {
        operation?.cancel()
        saveFilterSettings()
    }

    /// 连接原神前台后启动单曲演奏，与自动拾取共用任务互斥和停止入口。
    func startMusicGame() {
        run { app in
            try self.requireScreenAccess()
            try self.requireInputAccess()
            self.isMusicPlaying = true
            defer { self.isMusicPlaying = false }
            try await self.prepareInput(in: app)
            self.status = "正在等待千音雅集判定点…"
            try await AutoMusicGameTask.run(in: app) {
                self.status = "千音雅集演奏中。离开乐曲前请停止任务。"
            }
        }
    }

    func startAutoPick() {
        run { app in
            try self.requireScreenAccess()
            try self.requireInputAccess()
            self.isAutoPicking = true
            self.interactionCount = 0
            defer { self.isAutoPicking = false }
            let clock = ContinuousClock()
            var lastInput: ContinuousClock.Instant?
            PlayCoverGame.requestForeground(app)
            while !app.isTerminated {
                try Task.checkCancellation()
                guard PlayCoverGame.isForeground(app) else {
                    self.status = "自动拾取已暂停，切回原神后继续。"
                    try await Task.sleep(for: .milliseconds(250))
                    continue
                }

                let capturedAt = clock.now
                let match: PickPrompt
                do {
                    match = try await self.capturePrompt(in: app)
                } catch is PlayCoverGame.CaptureUnavailable {
                    self.status = "正在等待游戏画面。请还原原神窗口。"
                    try await Task.sleep(for: .milliseconds(250))
                    continue
                }
                if !PlayCoverGame.isForeground(app) { continue }
                let sinceLastInput = lastInput.map { capturedAt - $0 }
                if clock.now - capturedAt > .seconds(1) {
                    self.status = "本帧识别耗时较长，等待新画面。"
                } else if PickFrameRunner.isSettling(match, sinceLastInput: sinceLastInput) {
                    self.status = "拾取列表正在变化，等待下一帧。"
                } else if match.detected {
                    do {
                        let decision = try await self.evaluatePick(match: match)
                        guard decision.shouldPick else {
                            self.status = decision.reason
                            try await Task.sleep(for: .milliseconds(200))
                            continue
                        }
                        let sent = try await PickFrameRunner.run(prompt: match, sinceLastInput: sinceLastInput,
                                                               isForeground: {
                            clock.now - capturedAt <= .seconds(1) && PlayCoverGame.isForeground(app)
                        }) {
                            try await PlayCoverGame.tap(kVK_ANSI_F, in: app, holdDuration: .milliseconds(10))
                        }
                        if sent {
                            lastInput = clock.now
                            self.interactionCount += 1
                            self.status = "自动拾取运行中，已发送 \(self.interactionCount) 次交互。"
                            try await Task.sleep(for: .milliseconds(10))
                            continue
                        }
                        if clock.now - capturedAt > .seconds(1) {
                            self.status = "本帧识别耗时较长，等待新画面。"
                        }
                    } catch {
                        if !PlayCoverGame.isForeground(app) { continue }
                        throw error
                    }
                } else {
                    self.status = "自动拾取运行中，等待 F 提示。"
                }
                let remaining = Duration.milliseconds(100) - (clock.now - capturedAt)
                if remaining > .zero { try await Task.sleep(for: remaining) }
            }
            self.hasGame = false
            self.status = "原神已退出，自动拾取已停止。"
        }
    }

    func capturePreview() {
        run { app in
            try self.requireScreenAccess()
            let frame = try await PlayCoverGame.capture(processID: app.processIdentifier)
            try Task.checkCancellation()
            self.frame = frame
            self.status = "已截取 \(frame.width) × \(frame.height) 画面。"
        }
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
                self.status = "未识别到 F 提示（最高匹配度 \(score)）。"
                return
            }
            if let decision = self.nameFilter.decisionWithoutName(isExcludedIcon: match.isExcludedIcon), !decision.shouldPick {
                self.lastItemName = ""
                self.lastPickDecision = decision.reason
                self.status = "识别到 F（匹配度 \(score)）。\(decision.reason)"
                return
            }
            let name = try await self.readItemName(match: match)
            let decision = self.nameFilter.decide(name, isExcludedIcon: match.isExcludedIcon)
            self.lastPickDecision = decision.reason
            self.status = "识别到 F（匹配度 \(score)），物品名称：\(name ?? "未识别")。\(decision.reason)"
        }
    }

    func pickOnce() {
        run { app in
            try self.requireScreenAccess()
            try self.requireInputAccess()
            try await self.prepareInput(in: app)
            let match = try await self.capturePrompt(in: app)
            guard match.detected else {
                self.status = "未发现 F 提示（最高匹配度 \(match.score.formatted(.percent.precision(.fractionLength(0))))）。"
                return
            }
            let decision = try await self.evaluatePick(match: match)
            guard decision.shouldPick else {
                self.status = decision.reason
                return
            }

            try await PlayCoverGame.tap(kVK_ANSI_F, in: app)
            self.status = "已发送 F，正在复查提示…"
            try await Task.sleep(for: .milliseconds(250))
            let remaining = try await self.capturePrompt(in: app)
            self.status = remaining.detected ? "已发送 F，画面仍有 F 提示。" : "已发送 F，当前画面未再识别到 F 提示。"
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

    private func readItemName(match: PickPrompt) async throws -> String? {
        guard let frame else { return nil }
        let started = ContinuousClock.now
        let result = try await itemNameRecognizer.recognize(in: frame, prompt: match)
        try Task.checkCancellation()
        let elapsed = ContinuousClock.now - started
        itemNameMilliseconds = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
        let name = result.text.isEmpty ? nil : result.text
        lastItemName = name ?? ""
        return name
    }

    private func evaluatePick(match: PickPrompt) async throws -> PickDecision {
        let filter = nameFilter
        if let decision = filter.decisionWithoutName(isExcludedIcon: match.isExcludedIcon) {
            lastItemName = ""
            lastPickDecision = decision.reason
            return decision
        }
        let name = try await readItemName(match: match)
        let decision = nameFilter.decide(name, isExcludedIcon: match.isExcludedIcon)
        lastPickDecision = decision.reason
        return decision
    }

    private func capturePrompt(in app: NSRunningApplication) async throws -> PickPrompt {
        let clock = ContinuousClock()
        let started = clock.now
        let image = try await PlayCoverGame.capture(processID: app.processIdentifier)
        try Task.checkCancellation()
        frame = image
        let match = try await recognizer.detect(in: image)
        try Task.checkCancellation()
        let elapsed = clock.now - started
        recognitionMilliseconds = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
        return match
    }

    private func run(_ action: @escaping @MainActor (NSRunningApplication) async throws -> Void) {
        guard operation == nil else { return }
        guard let app = PlayCoverGame.running else {
            hasGame = false
            status = "请先用 PlayCover 启动原神，再试一次。"
            return
        }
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
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            throw PlayCoverGame.failure("请在「隐私与安全性 → 屏幕录制」授权 BetterGI Mac，重新打开后再试。")
        }
    }

    private func requireInputAccess() throws {
        guard CGPreflightPostEventAccess() || CGRequestPostEventAccess() else {
            throw PlayCoverGame.failure("请在「隐私与安全性 → 辅助功能」授权 BetterGI Mac，再试一次。")
        }
    }
}
