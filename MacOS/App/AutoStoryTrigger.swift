import AppKit
import Carbon.HIToolbox
import CoreGraphics
import os

/// 对话选择、延迟与连续任务共用一条状态机，每次动作使用当前帧的识别结果。
@MainActor
final class AutoStoryTrigger {
    private enum FollowUp {
        case daily(confirmed: Bool)
        case collect
        case reDispatch
        case exitExpedition
        case goods(remaining: [CGPoint], count: Int)
        case placeGoods(remaining: [CGPoint], count: Int)
        case deliverGoods
    }

    /// 用识别到的文字和位置区分两个连续出现的选项列表。
    private struct Target: Equatable {
        let box: AutoStoryBox
        let text: String
    }

    private struct PendingOption {
        let target: Target
        let since: ContinuousClock.Instant
        let voice: Bool
        var fallbackSince: ContinuousClock.Instant?
    }

    private let settings: AutoStorySettings
    private let audio: AutoStoryAudio
    private let vision = AutoStoryVision()
    private let logger = Logger(subsystem: "io.bettergi.mac.prototype", category: "AutoStory")
    private var lastTalkRecognition: Bool?
    private var lastInputKind: String?
    private var prepared = false
    private var nextCheck = ContinuousClock.now
    private var hangoutCoolingUntil = ContinuousClock.now
    private var nextBlack = ContinuousClock.now
    private var nextDialog = ContinuousClock.now
    private var lastTalk: ContinuousClock.Instant?
    private var closePageSince: ContinuousClock.Instant?
    private var pendingOption: PendingOption?
    private var pendingAdvance: ContinuousClock.Instant?
    private var lastChoiceSignal: ContinuousClock.Instant?
    private var followUp: FollowUp?
    private var earliestAction = ContinuousClock.now
    private var followUpExpires = ContinuousClock.now
    private var followUpBounds: CGRect?
    private var handlesScreen = false

    init(settings: AutoStorySettings, audio: AutoStoryAudio) {
        self.settings = settings
        self.audio = audio
    }

    func prepare() async {
        guard !prepared else { return }
        prepared = true
        await vision.warmUp()
    }

    /// 返回剧情是否占有画面，避免拾取把对话交互键当作地面拾取。
    func process(_ image: CGImage, displayedAt: ContinuousClock.Instant, maxAge: Duration,
                 source: PlayCoverGame.WindowSource, app: NSRunningApplication, windowSize: CGSize?,
                 key: String, keyCode: Int,
                 isCurrent: @MainActor () -> Bool, report: (String) -> Void,
                 receivedFrame: () -> Void, automate: Bool,
                 narrate: ((CGImage, Bool) -> Bool)? = nil, didAdvance: (() -> Void)? = nil) async throws -> Bool {
        let now = ContinuousClock.now
        guard now >= nextCheck else { return handlesScreen }
        guard isCurrent(), now - displayedAt <= maxAge,
              let bounds = PlayCoverGame.windowBounds(source.windowID, processID: app.processIdentifier),
              bounds.size == windowSize else { return true }
        nextCheck = now + .milliseconds(200)
        if followUp != nil, now >= followUpExpires || followUpBounds != bounds { followUp = nil }
        if followUp != nil, now < earliestAction { return true }

        var checks: AutoStoryVision.Checks = []
        let sinceTalk = lastTalk.map { now - $0 }
        if settings.enabled(.closePopups), sinceTalk.map({ $0 < .seconds(10) }) == true { checks.insert(.popups) }
        if settings.enabled(.submit), sinceTalk.map({ $0 < .seconds(3) }) == true { checks.insert(.goods) }
        if settings.enabled(.hangout) { checks.insert(.hangout) }
        switch followUp {
        case .daily: checks.insert(.daily)
        case .collect: checks.insert(.expedition)
        case .reDispatch: checks.insert(.expeditionRepeat)
        case .goods: checks.insert(.goods)
        case .placeGoods: checks.insert(.goodsConfirm)
        case .deliverGoods: checks.insert(.goodsDeliver)
        case .exitExpedition: checks.insert(.expeditionRepeat)
        case nil: break
        }

        guard let frame = try await vision.recognize(image, checks: checks, key: key) else {
            handlesScreen = false
            return false
        }
        try Task.checkCancellation()
        guard valid() else { return true }
        receivedFrame()
        let observation = frame.observation
        let isNarrating = narrate?(frame.image, observation.talk) == true
        guard automate, settings.enabled(.enabled), !isNarrating else {
            handlesScreen = observation.talk || isNarrating
            return handlesScreen
        }
        if lastTalkRecognition != observation.talk {
            lastTalkRecognition = observation.talk
            logger.notice("剧情画面 \(image.width) × \(image.height)，对话标识 \(observation.talk)，普通选项 \(observation.options.count)。")
        }
        let canSkipHangout = settings.enabled(.hangout) && settings.enabled(.hangoutSkip)
            && (observation.talk || sinceTalk.map { $0 < .seconds(10) } == true)
        handlesScreen = observation.talk || observation.black || followUp != nil
            || (canSkipHangout && observation.skip != nil)

        func valid() -> Bool {
            !Task.isCancelled && isCurrent()
                && ContinuousClock.now - displayedAt <= maxAge
                && PlayCoverGame.windowBounds(source.windowID, processID: app.processIdentifier) == bounds
        }

        func logInput(_ kind: String) {
            guard lastInputKind != kind else { return }
            lastInputKind = kind
            logger.notice("自动剧情已向前台原神发送输入：\(kind, privacy: .public)。")
        }

        @discardableResult
        func click(_ position: CGPoint, _ message: String) async throws -> Bool {
            guard valid() else { return false }
            let point = CGPoint(x: bounds.minX + bounds.width * (frame.content.minX + position.x * frame.content.width),
                                y: bounds.minY + bounds.height * (frame.content.minY + position.y * frame.content.height))
            guard CGDisplayBounds(CGMainDisplayID()).contains(point) || NSScreen.screens.contains(where: { screen in
                guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
                return CGDisplayBounds(number.uint32Value).contains(point)
            }) else { return false }
            guard CGPreflightPostEventAccess(),
                  let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left),
                  let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left)
            else { throw PlayCoverGame.failure("无法发送剧情鼠标事件，请检查辅助功能权限。") }
            down.setIntegerValueField(.mouseEventClickState, value: 1)
            up.setIntegerValueField(.mouseEventClickState, value: 1)
            down.post(tap: .cghidEventTap)
            defer {
                if PlayCoverGame.isForeground(app) { up.post(tap: .cghidEventTap) }
                else if !app.isTerminated { up.postToPid(app.processIdentifier) }
            }
            didAdvance?()
            logInput("鼠标点击")
            report("自动剧情：\(message)")
            try await Task.sleep(for: .milliseconds(32))
            return true
        }

        /// 每个阶段使用当前窗口几何，移动或缩放会取消连续点击。
        func move(to state: FollowUp, after delay: Duration, timeout: Duration) {
            followUp = state
            followUpBounds = bounds
            earliestAction = .now + delay
            followUpExpires = .now + timeout
            handlesScreen = true
        }

        @discardableResult
        func tap(_ code: Int, _ message: String) async throws -> Bool {
            guard valid() else { return false }
            try await PlayCoverGame.tap(code, in: app, holdDuration: .milliseconds(32))
            didAdvance?()
            logInput(code == kVK_Space ? "空格推进" : "剧情按键")
            report("自动剧情：\(message)")
            return true
        }

        switch followUp {
        case .daily(let confirmed):
            if observation.reward {
                if try await click(CGPoint(x: 0.5, y: 5.0 / 6), "关闭每日委托奖励") { followUp = nil }
                return true
            }
            if !confirmed, let confirm = observation.confirm,
               try await click(frame.point(confirm), "确认领取每日委托奖励") {
                followUp = .daily(confirmed: true)
                earliestAction = .now + .milliseconds(200)
                return true
            }
        case .collect:
            if let collect = observation.collect, try await click(frame.point(collect), "领取探索派遣奖励") {
                move(to: .reDispatch, after: .milliseconds(1100), timeout: .seconds(5))
            }
            return true
        case .reDispatch:
            if let reDispatch = observation.repeatExpedition, try await click(frame.point(reDispatch), "再次派遣") {
                move(to: .exitExpedition, after: .milliseconds(500), timeout: .seconds(3))
            }
            return true
        case .exitExpedition:
            if observation.talk || observation.main { followUp = nil }
            else if try await tap(kVK_Escape, "退出探索派遣") { followUp = nil }
            return true
        case .goods(let remaining, let count):
            guard observation.goodsScreen, let next = remaining.first else { return true }
            if try await click(next, "选择第 \(count + 1) 项物品") {
                move(to: .placeGoods(remaining: Array(remaining.dropFirst()), count: count + 1),
                     after: .milliseconds(650), timeout: .seconds(3))
            }
            return true
        case .placeGoods(let remaining, let count):
            if let confirm = observation.confirm, try await click(frame.point(confirm), "放入第 \(count) 项物品") {
                if remaining.isEmpty {
                    move(to: .deliverGoods, after: .milliseconds(500), timeout: .seconds(3))
                } else {
                    move(to: .goods(remaining: remaining, count: count), after: .milliseconds(200), timeout: .seconds(3))
                }
            }
            return true
        case .deliverGoods:
            if observation.goodsScreen, let confirm = observation.confirm,
               try await click(frame.point(confirm), "交付物品") { followUp = nil }
            return true
        case nil: break
        }

        if settings.enabled(.hangout) {
            if observation.talk, !observation.hangout.isEmpty {
                pendingAdvance = nil
                guard now >= hangoutCoolingUntil else { return true }
                let options = try await vision.options(in: frame, hangout: true)
                guard valid(), settings.enabled(.hangout) else { return true }
                let competingPrompt = !observation.options.isEmpty || observation.exclamation != nil || observation.interaction
                let replies = competingPrompt ? options.filter { !Self.normalize($0.text).isEmpty } : options
                if let chosen = chooseHangout(from: replies) {
                    handlesScreen = true
                    lastTalk = now
                    closePageSince = nil
                    if let pending = pendingHangout,
                       pending.target.box.rect.insetBy(dx: -2, dy: -2).contains(
                           CGPoint(x: chosen.box.rect.midX, y: chosen.box.rect.midY)) {
                        pendingHangout?.lastSeen = now
                    } else {
                        pendingHangout = (Target(box: chosen.box, text: chosen.text), now, now)
                    }
                    guard let pendingHangout else { return true }
                    let voiceReady = canChoose(pendingHangout.target, now: now, fallbackDelay: .zero)
                    guard voiceReady, now - pendingHangout.since >= settings.duration(.hangoutDelay) else { return true }
                    if try await click(frame.point(chosen.box), "邀约 · \(chosen.text.isEmpty ? "选择分支" : chosen.text)") {
                        self.pendingHangout = nil
                        clearOption()
                        hangoutCoolingUntil = .now + .milliseconds(1200)
                    }
                    return true
                }
                if !competingPrompt { return true }
            }
            // 等待过程中偶尔漏识别一帧时，保留计时并暂缓默认回复。
            if let pendingHangout, now - pendingHangout.lastSeen < .milliseconds(700) {
                handlesScreen = true
                pendingAdvance = nil
                return true
            }
        }
        if pendingHangout != nil {
            pendingHangout = nil
            clearOption()
        }

        let voiceMaximum = voiceWaitMaximum
        let showsChoice = observation.talk && (
            !observation.options.isEmpty || observation.exclamation != nil || observation.interaction
                || !observation.hangout.isEmpty
        )
        if showsChoice { lastChoiceSignal = now }
        if voiceMaximum > .zero, !showsChoice,
           lastChoiceSignal.map({ now - $0 < .milliseconds(700) }) == true {
            // 选项淡入或短暂漏识别时保留正在等待的目标，防止空格选中游戏默认回复。
            pendingAdvance = nil
            return true
        }

        if observation.talk {
            lastTalk = now
            closePageSince = nil
            if !observation.options.isEmpty || observation.exclamation != nil {
                pendingAdvance = nil
                guard now >= nextDialog else { return true }
                let options = try await vision.options(in: frame, hangout: false)
                guard valid() else { return true }
                let option = chooseOption(from: options)
                let service = option?.service
                if let exclamation = observation.exclamation, service == nil, settings.choice != .manual,
                   !options.contains(where: { row in
                       row.service != nil && !isSelectable(row)
                           && abs(row.box.rect.midY - exclamation.rect.midY) <= row.box.rect.height / 2
                   }) {
                    let target = Target(box: exclamation, text: "任务选项")
                    if canChoose(target, now: now), try await click(frame.point(exclamation), target.text) { clearOption() }
                    return true
                }
                guard let option else { clearOption(); return true }
                let target = Target(box: option.box, text: option.text)
                guard canChoose(target, now: now) else { return true }
                let label = service?.title ?? (option.text.isEmpty ? "点击对话选项" : option.text)
                let point = CGPoint(x: (option.box.rect.minX + min(30, option.box.rect.width / 2)) / frame.size.width,
                                    y: option.box.rect.midY / frame.size.height)
                if try await click(point, label) {
                    clearOption()
                    nextDialog = .now + .milliseconds(200)
                    if let service {
                        logger.notice("自动剧情选择凯瑟琳的\(service.title, privacy: .public)选项。")
                        switch service {
                        case .daily:
                            move(to: .daily(confirmed: false), after: .milliseconds(800), timeout: .seconds(10))
                        case .expedition:
                            move(to: .collect, after: .milliseconds(800), timeout: .seconds(4))
                        }
                    }
                }
                return true
            }
            if observation.interaction {
                pendingAdvance = nil
                guard settings.choice != .manual else { clearOption(); return true }
                let prompt = AutoStoryBox(x: 0, y: 0, width: 0, height: 0, selected: false, orange: false)
                if canChoose(Target(box: prompt, text: key), now: now),
                   try await tap(keyCode, "按下交互键 \(key)") { clearOption() }
                return true
            }

            clearOption()
            if let skip = observation.skip, canSkipHangout, now >= hangoutCoolingUntil,
               try await click(frame.point(skip), "跳过邀约已读剧情") {
                hangoutCoolingUntil = .now + .milliseconds(1200)
                return true
            }
            if settings.enabled(.quick), now >= hangoutCoolingUntil {
                pendingAdvance = pendingAdvance ?? now
                if let pendingAdvance, now - pendingAdvance >= settings.duration(.confirmDelay),
                   voiceAllowsAdvance(since: pendingAdvance, maximum: voiceMaximum),
                   try await tap(kVK_Space, "推进对话") {
                    self.pendingAdvance = nil
                }
            } else {
                pendingAdvance = nil
            }
            return true
        }

        clearOption()
        pendingAdvance = nil
        if let skip = observation.skip, canSkipHangout, now >= hangoutCoolingUntil,
           try await click(frame.point(skip), "跳过邀约已读剧情") {
            hangoutCoolingUntil = .now + .milliseconds(1200)
            return true
        }
        if !observation.goods.isEmpty {
            move(to: .goods(remaining: observation.goods.map(frame.point), count: 0), after: .zero, timeout: .seconds(3))
            return true
        }
        if let triangle = observation.triangle {
            handlesScreen = true
            if try await click(frame.point(triangle), "关闭道具弹页") { lastTalk = .now }
            return true
        }
        if observation.characterPopup {
            handlesScreen = true
            if try await click(CGPoint(x: 0.05, y: 0.09), "关闭角色介绍弹页") { lastTalk = .now }
            return true
        }
        if observation.closePage {
            handlesScreen = true
            closePageSince = closePageSince ?? now
            if let closePageSince, now - closePageSince >= .milliseconds(200),
               try await tap(kVK_Escape, "关闭剧情弹页") { self.closePageSince = nil }
            return true
        }
        closePageSince = nil
        if observation.black, now >= nextBlack,
           try await click(CGPoint(x: 0.5, y: 0.5), "推进黑屏剧情") {
            nextBlack = .now + .milliseconds(1200)
        }
        return handlesScreen
    }

    /// 等待同一行邀约回复时保持稳定的起始时间，并记录最后一次识别到该行的时间。
    private var pendingHangout: (target: Target, since: ContinuousClock.Instant, lastSeen: ContinuousClock.Instant)?

    /// 图标和文字只识别服务类型，橙色高亮才表示凯瑟琳的对应服务可领取。
    private func isSelectable(_ option: AutoStoryVision.Option) -> Bool {
        guard let service = option.service else { return true }
        return option.orange && settings.enabled(service.setting)
    }

    /// 自定义命中优先，然后按原版的关键词、特殊选项和默认顺序选择。
    private func chooseOption(from options: [AutoStoryVision.Option]) -> AutoStoryVision.Option? {
        let candidates = options.filter { isSelectable($0) }
        let custom = settings.customRules
        if let match = candidates.first(where: { option in custom.contains(where: { option.text.contains($0) }) }) {
            return match
        }
        guard settings.choice != .manual else { return nil }
        let rules = settings.catalog
        for option in options {
            if isSelectable(option), rules.select.contains(where: { option.text.contains($0) }) { return option }
            if rules.pause.contains(where: { option.text.contains($0) }) { return nil }
        }
        if let service = candidates.first(where: { $0.service != nil }) { return service }
        let replies = candidates
        if let highlighted = replies.first(where: \.orange) { return highlighted }
        if options.contains(where: { option in rules.defaultPause.contains(where: { option.text.contains($0) }) }) {
            return nil
        }
        switch settings.choice {
        case .first: return replies.first
        case .last: return replies.last
        case .random:
            // 延迟期间维持随机决定，直到同一选项消失或被点选。
            return replies.first { option in
                pendingOption?.target == Target(box: option.box, text: option.text)
            } ?? replies.randomElement()
        case .manual: return nil
        }
    }

    private func chooseHangout(from options: [AutoStoryVision.Option]) -> AutoStoryVision.Option? {
        let keywords = settings.catalog.keywords(character: settings[.character], ending: settings[.ending])
            .map(Self.normalize).filter { !$0.isEmpty }
        let matches = options.flatMap { option in
            let text = Self.normalize(option.text)
            return keywords.filter { text.contains($0) }.map { (option, text == $0, $0.count) }
        }
        let target = matches.sorted {
            if $0.1 != $1.1 { return $0.1 }
            if $0.2 != $1.2 { return $0.2 > $1.2 }
            return $0.0.box.y < $1.0.box.y
        }.first?.0
        return target ?? options.first { !$0.box.selected } ?? options.first
    }

    private var voiceWaitMaximum: Duration {
        settings.enabled(.waitForVoice) ? settings.duration(.voiceTimeout) : .zero
    }

    /// 开启语音等待后，快速推进同样会等待正在播放的台词，纯文本只用较短的起播宽限。
    private func voiceAllowsAdvance(since start: ContinuousClock.Instant, maximum: Duration) -> Bool {
        guard maximum > .zero else { return true }
        if case .waiting = audio.waitResult(since: start, maximum: maximum, speechStartGrace: .seconds(1)) {
            return false
        }
        return true
    }

    private func canChoose(_ target: Target, now: ContinuousClock.Instant, fallbackDelay: Duration? = nil) -> Bool {
        let maximum = voiceWaitMaximum
        let voice = maximum > .zero
        let delay = fallbackDelay ?? settings.duration(.optionDelay)
        if pendingOption?.target != target || pendingOption?.voice != voice {
            pendingOption = PendingOption(target: target, since: now, voice: voice)
        }
        guard let pending = pendingOption else { return false }
        if voice, pending.fallbackSince == nil {
            switch audio.waitResult(since: pending.since, maximum: maximum) {
            case .done: return true
            case .waiting(let status):
                audio.report(status)
                return false
            case .unavailable:
                pendingOption?.fallbackSince = now
                audio.report("无法读取游戏音频，使用固定延迟")
            }
        }
        return now - (pendingOption?.fallbackSince ?? pending.since) >= delay
    }

    private func clearOption() {
        pendingOption = nil
        audio.report("当前没有等待选项")
    }

    /// 失焦、停用或更换目标时放弃尚未完成的画面操作。
    func reset() {
        lastTalk = nil
        lastTalkRecognition = nil
        lastInputKind = nil
        closePageSince = nil
        clearOption()
        pendingAdvance = nil
        lastChoiceSignal = nil
        pendingHangout = nil
        followUp = nil
        followUpBounds = nil
        handlesScreen = false
        nextCheck = .now
        nextDialog = .now
        nextBlack = .now
        hangoutCoolingUntil = .now
    }

    func close() async { reset(); await vision.close() }

    private nonisolated static func normalize(_ text: String) -> String { text.filter { !$0.isWhitespace && !$0.isPunctuation } }
}
