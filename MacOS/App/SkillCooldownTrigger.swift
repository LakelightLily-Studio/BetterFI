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

    private struct SkillUse {
        let slot: Int
        let releasedAt: ContinuousClock.Instant
    }

    private let settings: SkillCooldownSettings
    private let overlay: SkillCooldownOverlay
    private let worker = MapRecognitionWorker(scene: .teyvat, method: "SIFT")
    private let logger = Logger(subsystem: "io.bettergi.mac.prototype", category: "SkillCooldown")
    private var recognition: Task<Void, Never>?
    private var generation: UInt64 = 0
    private var nextSample = ContinuousClock.now
    private var nextTeamRead = ContinuousClock.now
    private var lastHUD: ContinuousClock.Instant?
    private var active: ActiveFrame?
    private var switchCandidate: Int?
    private var cachedSample: Sample?
    private var team = [String?](repeating: nil, count: 4)
    private var deadlines = [ContinuousClock.Instant?](repeating: nil, count: 4)
    private var teamNeedsValidation = true
    private var coOpSeen = false
    private var keyWasDown = false
    private var pressedSlot: Int?
    private var skillUse: SkillUse?
    private var lastError: String?

    init(settings: SkillCooldownSettings, overlay: SkillCooldownOverlay) {
        self.settings = settings
        self.overlay = overlay
    }

    func submit(_ windowImage: CGImage, surfaceContent: CGRect?, at displayedAt: ContinuousClock.Instant, repeated: Bool,
                app: NSRunningApplication, windowID: CGWindowID,
                isCurrent: @escaping @MainActor () -> Bool, onCoOp: @escaping @MainActor () -> Void) {
        let now = ContinuousClock.now
        if let lastHUD, now - lastHUD > .milliseconds(600) { leaveHUD() }
        observeSkillKey(now)
        guard recognition == nil, now >= nextSample, now - displayedAt < .milliseconds(300) else { return }
        nextSample = now + .milliseconds(lastHUD == nil ? 100 : 65)
        let token = generation
        recognition = Task {
            defer { recognition = nil }
            do {
                let identify = now >= nextTeamRead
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
                    leaveHUD()
                    if coOpSeen { onCoOp() }
                    else { coOpSeen = true }
                    return
                }
                coOpSeen = false
                guard let hud else {
                    if lastHUD.map({ displayedAt - $0 >= .milliseconds(250) }) ?? true { leaveHUD() }
                    return
                }
                lastHUD = displayedAt
                if didIdentify, let names = hud.team, names.count == 4 {
                    updateTeam(names)
                    let delay = names.contains(nil) ? 0.7 : 3.0
                    nextTeamRead = .now + .seconds(delay)
                }

                if let slot = confirmedSlot(hud.activeSlot) {
                    let prior = active
                    if let prior, prior.slot != slot {
                        // 切人动画可能先遮住战技数字，再改变出战槽位。
                        for number in [prior.number, prior.previousNumber].compactMap({ $0 })
                        where displayedAt - number.time < .milliseconds(500) {
                            let remaining = try await readCooldown(number)
                            guard valid(token, at: displayedAt, isCurrent: isCurrent) else { return }
                            guard let remaining else { continue }
                            setCooldown(remaining, slot: prior.slot, at: number.time)
                            break
                        }
                        applyFallback(slot: prior.slot, now: .now)
                    }

                    if prior?.source !== windowImage || prior?.slot != slot {
                        let number = numberFrame(in: sample.image, at: displayedAt)
                        if settings.triggerOnSkillUse, !repeated, let number {
                            let remaining = try await readCooldown(number)
                            guard valid(token, at: displayedAt, isCurrent: isCurrent) else { return }
                            if let remaining { setCooldown(remaining, slot: slot, at: displayedAt) }
                        }
                        active = ActiveFrame(slot: slot, source: windowImage, number: number,
                                             previousNumber: prior?.slot == slot ? prior?.number : nil)
                    }
                    if settings.triggerOnSkillUse { applyFallback(slot: slot, now: displayedAt) }
                }
                guard let bounds = PlayCoverGame.windowBounds(windowID, processID: app.processIdentifier) else {
                    leaveHUD()
                    return
                }
                let remaining = deadlines.map { max(0, $0.map { secondsValue($0 - ContinuousClock.now) } ?? 0) }
                overlay.render(remaining: remaining, offsetY: hud.offsetY,
                               imageSize: MapRecognitionWorker.skillFrameSize(sample.image),
                               window: bounds)
            } catch {
                guard !Task.isCancelled, token == generation else { return }
                leaveHUD()
                if lastError != error.localizedDescription {
                    lastError = error.localizedDescription
                    logger.error("冷却提示识别失败：\(error.localizedDescription, privacy: .public)")
                }
                nextSample = .now + .seconds(1)
            }
        }
    }

    /// 离开游戏画面或更换窗口时拒绝在途结果，重新识别队伍后再沿用未到期的冷却。
    func reset(discardCooldowns: Bool = false) {
        generation &+= 1
        cachedSample = nil
        nextSample = .now
        leaveHUD()
        coOpSeen = false
        if discardCooldowns {
            deadlines = Array(repeating: nil, count: 4)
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
        active = nil
        switchCandidate = nil
        pressedSlot = nil
        skillUse = nil
        keyWasDown = false
        teamNeedsValidation = true
        nextTeamRead = .now
        overlay.hide()
    }

    private func valid(_ token: UInt64, at time: ContinuousClock.Instant, isCurrent: @MainActor () -> Bool) -> Bool {
        !Task.isCancelled && token == generation && settings.enabled && isCurrent() && .now - time < .milliseconds(650)
    }

    private func updateTeam(_ names: [String?]) {
        for slot in deadlines.indices {
            guard teamNeedsValidation || names[slot] != nil else { continue }
            if team[slot] != names[slot] || names[slot] == nil {
                deadlines[slot] = nil
                if skillUse?.slot == slot { skillUse = nil }
            }
            team[slot] = names[slot]
        }
        teamNeedsValidation = false
    }

    /// 切人动画可能在一帧中同时改变编号和技能区，连续两次识别再关联冷却。
    private func confirmedSlot(_ slot: Int?) -> Int? {
        guard let slot, deadlines.indices.contains(slot) else {
            switchCandidate = nil
            return nil
        }
        if let active, slot != active.slot, switchCandidate != slot {
            switchCandidate = slot
            return nil
        }
        switchCandidate = nil
        return slot
    }

    private func observeSkillKey(_ now: ContinuousClock.Instant) {
        let down = CGEventSource.keyState(.hidSystemState, key: CGKeyCode(kVK_ANSI_E))
        if down, !keyWasDown { pressedSlot = active?.slot }
        if !down, keyWasDown, let pressedSlot {
            skillUse = SkillUse(slot: pressedSlot, releasedAt: now)
            self.pressedSlot = nil
        }
        keyWasDown = down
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
        if let previous = deadlines[slot], previous > time + .milliseconds(200),
           abs(secondsValue(previous - deadline)) >= 2,
           skillUse?.slot != slot || time - (skillUse?.releasedAt ?? time) > .seconds(1.2) {
            // 单帧 OCR 不能把正在正常递减的数字跳到另一个量级。
            return
        }
        deadlines[slot] = deadline
        if skillUse?.slot == slot { skillUse = nil }
    }

    private func secondsValue(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) + Double(components.attoseconds) / 1e18
    }

    private func applyFallback(slot: Int, now: ContinuousClock.Instant) {
        guard let use = skillUse, use.slot == slot,
              now - use.releasedAt >= .milliseconds(settings.triggerOnSkillUse ? 400 : 0),
              now - use.releasedAt < .seconds(1.2), deadlines[slot].map({ $0 <= use.releasedAt }) != false,
              let identity = team[slot], let seconds = settings.fallbackSeconds(for: identity) else { return }
        deadlines[slot] = use.releasedAt + .seconds(seconds)
        skillUse = nil
    }
}
