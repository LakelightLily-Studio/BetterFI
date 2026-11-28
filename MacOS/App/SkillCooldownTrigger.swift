import AppKit
import Carbon.HIToolbox
import os

/// 跟踪四个队伍槽位，切人时用切换前的画面读取冷却，使用单调时钟独立倒计时。
@MainActor
final class SkillCooldownTrigger {
    private struct HUD: Decodable, Sendable {
        let coOp: Bool
        let activeSlot: Int?
        let offsetY: Double
        let team: [String?]?
    }

    private struct Sample {
        let source: CGImage
        let image: CGImage
        let hud: HUD?
    }

    private struct NumberFrame {
        let image: CGImage
        let time: ContinuousClock.Instant
    }

    private struct ActiveFrame {
        let slot: Int
        let source: CGImage
        let number: NumberFrame?
        let previousNumber: NumberFrame?
    }

    private struct SkillPress {
        let slot: Int
        let time: ContinuousClock.Instant
    }

    private struct SkillUse {
        let pressedAt: ContinuousClock.Instant
        let releasedAt: ContinuousClock.Instant
    }

    private struct OverlayLayout {
        let offsetY: Double
        let imageSize: CGSize
    }

    private struct SlotObservation {
        let slot: Int
        let time: ContinuousClock.Instant
    }

    private struct SwitchRequest {
        let from: Int
        let to: Int
        let time: ContinuousClock.Instant
    }

    private struct Cooldown {
        let deadline: ContinuousClock.Instant
        let estimatedFrom: ContinuousClock.Instant?
    }

    private static let hudGrace: Duration = .milliseconds(900)
    private static let partyKeys = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4].map { CGKeyCode($0) }
    private let settings: SkillCooldownSettings
    private let overlay: SkillCooldownOverlay
    private let keyIsDown: @MainActor (CGKeyCode) -> Bool
    private let worker = MapRecognitionWorker(scene: .teyvat, method: "SIFT")
    private let logger = Logger(subsystem: "io.bettergi.mac.prototype", category: "SkillCooldown")
    private var recognition: Task<Void, Never>?
    private var keyPolling: Task<Void, Never>?
    private var generation: UInt64 = 0
    private var nextSample = ContinuousClock.now
    private var nextTeamRead = ContinuousClock.now
    private var lastHUD: ContinuousClock.Instant?
    private var layout: OverlayLayout?
    private var layoutCandidate: Double?
    private var active: ActiveFrame?
    private var switchCandidate: SlotObservation?
    private var switchRequest: SwitchRequest?
    private var transitionUntil: ContinuousClock.Instant?
    private var cachedSample: Sample?
    private var team = [String?](repeating: nil, count: 4)
    private var cooldowns = [Cooldown?](repeating: nil, count: 4)
    private var teamCandidates = [String?](repeating: nil, count: 4)
    private var teamNeedsValidation = true
    private var coOpSince: ContinuousClock.Instant?
    private var coOpSource: CGImage?
    private var keyWasDown = false
    private var partyKeysDown = 0
    private var skillPress: SkillPress?
    private var skillUses: [Int: SkillUse] = [:]
    private var lastError: String?

    init(settings: SkillCooldownSettings, overlay: SkillCooldownOverlay,
         keyIsDown: @escaping @MainActor (CGKeyCode) -> Bool = {
             CGEventSource.keyState(.hidSystemState, key: $0)
         }) {
        self.settings = settings
        self.overlay = overlay
        self.keyIsDown = keyIsDown
    }

    func submit(_ windowImage: CGImage, surfaceContent: CGRect?, at displayedAt: ContinuousClock.Instant, repeated: Bool,
                app: NSRunningApplication, windowID: CGWindowID,
                isCurrent: @escaping @MainActor () -> Bool, onCoOp: @escaping @MainActor () -> Void) {
        let now = ContinuousClock.now
        expireHUD(at: now)
        guard recognition == nil, now >= nextSample, now - displayedAt < .milliseconds(300) else { return }
        let recentCast = active.flatMap { skillUses[$0.slot] }.map { now - $0.releasedAt < .milliseconds(250) } ?? false
        nextSample = now + .milliseconds(lastHUD == nil ? 100 : (inTransition(at: now) || recentCast ? 30 : 65))
        let token = generation
        recognition = Task {
            defer { recognition = nil }
            do {
                let identify = now >= nextTeamRead && !inTransition(at: now)
                let sample: Sample
                let didIdentify: Bool
                if let cachedSample, cachedSample.source === windowImage, !identify || cachedSample.hud == nil {
                    sample = cachedSample
                    didIdentify = false
                } else {
                    let (image, _) = MapCaptureContent.cropWindowSurface(windowImage, reportedContent: surfaceContent)
                    let command: MapRecognitionWorker.Command = identify ? .skillCooldownTeam : .skillCooldownHUD
                    let hud = try await worker.recognize(HUD?.self, command: command, image: image)
                    sample = Sample(source: windowImage, image: image, hud: hud)
                    didIdentify = identify
                }
                guard valid(token, at: displayedAt, isCurrent: isCurrent) else { return }
                cachedSample = sample
                let hud = sample.hud
                lastError = nil
                if let hud, hud.coOp {
                    // 换人高亮可能误命中联机模板，同一张缓存截图也不算第二次确认。
                    if inTransition(at: .now) {
                        clearCoOpObservation()
                    } else if let coOpSince, displayedAt - coOpSince >= .milliseconds(250),
                              coOpSource !== windowImage {
                        leaveHUD()
                        onCoOp()
                    } else if coOpSince == nil {
                        coOpSince = displayedAt
                        coOpSource = windowImage
                    }
                    return
                }
                clearCoOpObservation()
                guard let hud else {
                    render(app: app, windowID: windowID)
                    return
                }
                lastHUD = .now
                if layout == nil || (hud.activeSlot == active?.slot && !inTransition(at: .now)) {
                    updateLayout(offsetY: hud.offsetY, imageSize: MapRecognitionWorker.skillFrameSize(sample.image))
                }
                let activeSlot = repeated
                    ? (hud.activeSlot == active?.slot ? hud.activeSlot : nil)
                    : confirmedSlot(hud.activeSlot, at: displayedAt)
                if didIdentify, activeSlot != nil, !inTransition(at: .now),
                   let names = hud.team, names.count == 4 {
                    let needsFollowUp = updateTeam(names) || names.contains(nil)
                    nextTeamRead = .now + .seconds(needsFollowUp ? 0.7 : 3.0)
                }

                if let slot = activeSlot {
                    let prior = active
                    if let prior, prior.slot != slot {
                        // 槽位判断已完成，先交接状态，等待 OCR 时输入仍会分配给新槽位。
                        active = ActiveFrame(slot: slot, source: windowImage, number: nil, previousNumber: nil)
                        transitionUntil = .now + .milliseconds(800)
                        // 切人动画可能先遮住战技数字，再改变出战槽位。
                        let pressedAt = skillUses[prior.slot]?.pressedAt
                            ?? (skillPress?.slot == prior.slot ? skillPress?.time : nil)
                            ?? cooldowns[prior.slot]?.estimatedFrom
                        for number in [prior.number, prior.previousNumber].compactMap({ $0 })
                        where displayedAt - number.time < .milliseconds(500) {
                            if let pressedAt, number.time < pressedAt { continue }
                            let remaining = try await readCooldown(number)
                            guard valid(token, at: displayedAt, isCurrent: isCurrent) else { return }
                            guard let remaining else { continue }
                            setCooldown(remaining, slot: prior.slot, at: number.time)
                            break
                        }
                    }

                    let leavingSlot = switchRequest.map {
                        $0.from == slot && displayedAt >= $0.time && displayedAt - $0.time < .seconds(1)
                    } ?? false
                    if !leavingSlot, prior?.source !== windowImage || prior?.slot != slot {
                        let number = numberFrame(in: sample.image, at: displayedAt)
                        if settings.triggerOnSkillUse, !repeated, let number {
                            let remaining = try await readCooldown(number)
                            guard valid(token, at: displayedAt, isCurrent: isCurrent) else { return }
                            if let remaining { setCooldown(remaining, slot: slot, at: displayedAt) }
                        }
                        active = ActiveFrame(slot: slot, source: windowImage, number: number,
                                             previousNumber: prior?.slot == slot ? prior?.number : nil)
                    }
                    startSkillKeyPolling(in: app, windowID: windowID)
                }
                applyPendingFallbacks(at: .now)
                render(app: app, windowID: windowID)
            } catch {
                guard !Task.isCancelled, token == generation, settings.enabled, isCurrent() else { return }
                clearCoOpObservation()
                if lastError != error.localizedDescription {
                    lastError = error.localizedDescription
                    logger.error("冷却提示识别失败：\(error.localizedDescription, privacy: .public)")
                }
                nextSample = .now + (lastHUD == nil ? .seconds(1) : .milliseconds(100))
                render(app: app, windowID: windowID)
            }
        }
    }

    /// 离开游戏画面或更换窗口时拒绝在途结果，重新识别队伍后再沿用未到期的冷却。
    func reset(discardCooldowns: Bool = false) {
        generation &+= 1
        cachedSample = nil
        nextSample = .now
        leaveHUD()
        clearCoOpObservation()
        if discardCooldowns {
            cooldowns = Array(repeating: nil, count: 4)
            team = Array(repeating: nil, count: 4)
        }
    }

    func close() async {
        reset()
        recognition?.cancel()
        await recognition?.value
        await worker.close()
    }

    private func leaveHUD() {
        lastHUD = nil
        layout = nil
        layoutCandidate = nil
        active = nil
        switchCandidate = nil
        switchRequest = nil
        transitionUntil = nil
        keyPolling?.cancel()
        keyPolling = nil
        skillPress = nil
        skillUses.removeAll()
        keyWasDown = false
        partyKeysDown = 0
        teamNeedsValidation = true
        teamCandidates = Array(repeating: nil, count: 4)
        nextTeamRead = .now
        overlay.hide()
    }

    private func valid(_ token: UInt64, at time: ContinuousClock.Instant, isCurrent: @MainActor () -> Bool) -> Bool {
        !Task.isCancelled && token == generation && settings.enabled && isCurrent() && .now - time < .milliseconds(650)
    }

    private func updateTeam(_ names: [String?]) -> Bool {
        for slot in cooldowns.indices {
            guard let name = names[slot] else {
                if teamNeedsValidation {
                    cooldowns[slot] = nil
                    team[slot] = nil
                }
                teamCandidates[slot] = nil
                continue
            }
            if let previous = team[slot], previous != name {
                guard teamCandidates[slot] == name else {
                    teamCandidates[slot] = name
                    continue
                }
                cooldowns[slot] = nil
                skillUses[slot] = nil
            }
            team[slot] = name
            teamCandidates[slot] = nil
        }
        teamNeedsValidation = false
        return teamCandidates.contains { $0 != nil }
    }

    /// 沿用最近一次确认的位置，持续出现的队伍布局变化才重新定位。
    private func updateLayout(offsetY: Double, imageSize: CGSize) {
        let candidate = OverlayLayout(offsetY: offsetY, imageSize: imageSize)
        guard let layout else {
            self.layout = candidate
            return
        }
        guard abs(offsetY - layout.offsetY) >= 5 else {
            layoutCandidate = nil
            return
        }
        if let previous = layoutCandidate, abs(previous - offsetY) <= 2 {
            self.layout = candidate
            layoutCandidate = nil
        } else {
            layoutCandidate = offsetY
        }
    }

    private func render(app: NSRunningApplication, windowID: CGWindowID) {
        let now = ContinuousClock.now
        guard let layout, lastHUD != nil,
              let bounds = PlayCoverGame.windowBounds(windowID, processID: app.processIdentifier) else { return }
        let remaining = cooldowns.map { max(0, $0.map { secondsValue($0.deadline - now) } ?? 0) }
        overlay.render(remaining: remaining, offsetY: layout.offsetY, imageSize: layout.imageSize, window: bounds)
    }

    /// 编号键与画面一致可确认切换。没有按键线索时，允许两次有效观测之间漏识。
    private func confirmedSlot(_ slot: Int?, at time: ContinuousClock.Instant) -> Int? {
        guard let slot, cooldowns.indices.contains(slot) else { return nil }
        if let active, slot != active.slot {
            let matchesKey = switchRequest.map { $0.from == active.slot && $0.to == slot &&
                time >= $0.time && time - $0.time < .seconds(1) } ?? false
            let matchesCandidate = switchCandidate.map { $0.slot == slot &&
                time > $0.time && time - $0.time < .milliseconds(400) } ?? false
            if !matchesKey, !matchesCandidate {
                switchCandidate = SlotObservation(slot: slot, time: time)
                layoutCandidate = nil
                transitionUntil = .now + .milliseconds(800)
                return nil
            }
        }
        switchCandidate = nil
        return slot
    }

    private func inTransition(at now: ContinuousClock.Instant) -> Bool {
        transitionUntil.map { now < $0 } ?? false
    }

    private func expireHUD(at now: ContinuousClock.Instant) {
        guard let lastHUD, !inTransition(at: now), now - lastHUD >= Self.hudGrace else { return }
        leaveHUD()
    }

    private func clearCoOpObservation() {
        coOpSince = nil
        coOpSource = nil
    }

    /// 轮询按键并独立刷新计时，识别延迟期间沿用已经确认的布局。
    private func startSkillKeyPolling(in app: NSRunningApplication, windowID: CGWindowID) {
        guard keyPolling == nil else { return }
        keyWasDown = keyIsDown(CGKeyCode(kVK_ANSI_E))
        partyKeysDown = partyKeyMask()
        keyPolling = Task { [weak self] in
            var nextRender = ContinuousClock.now
            while !Task.isCancelled, self != nil {
                guard let self else { return }
                let now = ContinuousClock.now
                self.pollKeys(in: app, at: now)
                if now >= nextRender {
                    guard self.settings.enabled, PlayCoverGame.isForeground(app) else {
                        self.leaveHUD()
                        return
                    }
                    self.expireHUD(at: now)
                    if Task.isCancelled { return }
                    self.applyPendingFallbacks(at: now)
                    self.render(app: app, windowID: windowID)
                    nextRender = now + .milliseconds(100)
                }
                do { try await Task.sleep(for: .milliseconds(10)) }
                catch { return }
            }
        }
    }

    private func partyKeyMask() -> Int {
        Self.partyKeys.enumerated().reduce(0) { mask, key in
            keyIsDown(key.element) ? mask | (1 << key.offset) : mask
        }
    }

    private func pollKeys(in app: NSRunningApplication, at now: ContinuousClock.Instant) {
        let down = keyIsDown(CGKeyCode(kVK_ANSI_E))
        let partyDown = partyKeyMask()
        let newPartyKeys = partyDown & ~partyKeysDown
        let skillChanged = down != keyWasDown
        keyWasDown = down
        partyKeysDown = partyDown
        guard skillChanged || newPartyKeys != 0 else { return }
        guard settings.enabled, lastHUD != nil,
              PlayCoverGame.isForeground(app) else {
            skillPress = nil
            return
        }
        if skillChanged {
            if down, let slot = active?.slot {
                skillPress = SkillPress(slot: slot, time: now)
            } else if let press = skillPress {
                skillUses[press.slot] = SkillUse(pressedAt: press.time, releasedAt: now)
                skillPress = nil
                nextSample = now
            }
        }
        if let slot = active?.slot, newPartyKeys.nonzeroBitCount == 1 {
            let target = newPartyKeys.trailingZeroBitCount
            if target != slot {
                switchRequest = SwitchRequest(from: slot, to: target, time: now)
                transitionUntil = now + .milliseconds(1250)
                layoutCandidate = nil
                nextSample = now
            }
        }
    }

    private func numberFrame(in image: CGImage, at time: ContinuousClock.Instant) -> NumberFrame? {
        let size = MapRecognitionWorker.skillFrameSize(image)
        let scale = min(size.width / 1920, 1)
        let transform = CGAffineTransform(scaleX: Double(image.width) / size.width, y: Double(image.height) / size.height)
        let rect = CGRect(x: size.width - 241 * scale, y: size.height - 97 * scale,
                          width: 41 * scale, height: 18 * scale).applying(transform).integral
        guard let crop = image.cropping(to: rect) else { return nil }
        return NumberFrame(image: crop, time: time)
    }

    private func readCooldown(_ frame: NumberFrame) async throws -> Double? {
        try await worker.recognize(Double?.self, command: .skillCooldownNumber, image: frame.image)
    }

    private func setCooldown(_ seconds: Double, slot: Int, at time: ContinuousClock.Instant) {
        let deadline = time + .seconds(seconds)
        let matchesUse = skillUses[slot].map { time >= $0.pressedAt && time - $0.releasedAt < .seconds(1.2) } ?? false
        if let previous = cooldowns[slot], previous.estimatedFrom == nil, previous.deadline > time + .milliseconds(200),
           abs(secondsValue(previous.deadline - deadline)) >= 2, !matchesUse {
            // 单帧 OCR 不能把正在正常递减的数字跳到另一个量级。
            return
        }
        cooldowns[slot] = Cooldown(deadline: deadline, estimatedFrom: nil)
        if matchesUse { skillUses[slot] = nil }
    }

    private func secondsValue(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) + Double(components.attoseconds) / 1e18
    }

    private func applyPendingFallbacks(at now: ContinuousClock.Instant) {
        for slot in cooldowns.indices {
            guard let use = skillUses[slot] else { continue }
            let age = now - use.releasedAt
            if age >= .seconds(1.2) || cooldowns[slot].map({ $0.deadline > use.releasedAt }) == true {
                skillUses[slot] = nil
                continue
            }
            let requestedSwitch = switchRequest.map {
                $0.from == slot && use.pressedAt <= $0.time && now - $0.time >= .milliseconds(120)
                    && now - $0.time < .seconds(1)
            } ?? false
            guard active?.slot != slot || requestedSwitch || (settings.triggerOnSkillUse && age >= .milliseconds(400)),
                  let identity = team[slot], let seconds = settings.fallbackSeconds(for: identity) else { continue }
            cooldowns[slot] = Cooldown(deadline: use.releasedAt + .seconds(seconds), estimatedFrom: use.pressedAt)
            skillUses[slot] = nil
        }
    }
}
