import Foundation

struct FaritoneInteractionRules: Encodable, Equatable, Sendable {
    let story, quick, daily, expedition, hangout, skip_read, submit, close, voice, teleport: Bool
    let choice: String
    let reply_ms, branch_ms, advance_ms, list_ms, panel_ms: Int
    let priorities, select, pause, default_pause, ending: [String]

    @MainActor
    init(story: Bool, teleport: Bool, settings: AutoStorySettings, map: QuickTeleportSettings) {
        self.story = story
        self.teleport = teleport
        quick = settings.enabled(.quick)
        daily = settings.enabled(.daily)
        expedition = settings.enabled(.expedition)
        hangout = settings.enabled(.hangout)
        skip_read = settings.enabled(.hangoutSkip)
        submit = settings.enabled(.submit)
        close = settings.enabled(.closePopups)
        voice = settings.enabled(.waitForVoice) && settings.duration(.voiceTimeout) > .zero
        choice = switch settings.choice {
        case .first: "first"
        case .last: "last"
        case .random: "random"
        case .manual: "manual"
        }
        func delay(_ key: AutoStorySettings.Key) -> Int {
            let parts = settings.duration(key).components
            return Int(parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000)
        }
        reply_ms = delay(.optionDelay)
        branch_ms = delay(.hangoutDelay)
        advance_ms = delay(.confirmDelay)
        list_ms = map[.list]
        panel_ms = map[.panel]
        priorities = story ? settings.customRules : []
        select = story ? settings.catalog.select : []
        pause = story ? settings.catalog.pause : []
        default_pause = story ? settings.catalog.defaultPause : []
        ending = story && hangout ? settings.catalog.keywords(character: settings[.character], ending: settings[.ending]) : []
    }
}

struct FaritoneInteractionResult: Sendable {
    let ready: Bool
    let voice: String
    let advance: Bool
    let action: String?
    let name: String

    var message: String? {
        switch action {
        case "reply": "Faritone 已选择回复：\(name)"
        case "advance": "Faritone 已提交剧情推进。"
        case "branch": "Faritone 已选择邀约分支：\(name)"
        case "skip": "Faritone 已提交跳过已读剧情。"
        case "waypoint": "Faritone 已选择传送候选：\(name)"
        case "teleport": "Faritone 已提交传送：\(name)"
        case "narration": "Faritone 已提交旁白推进。"
        case "follow_up": "Faritone 已提交：\(name)"
        default: nil
        }
    }
}

@MainActor
struct FaritoneVoiceGate {
    private var pending: (token: String, since: ContinuousClock.Instant, advance: Bool)?

    mutating func observe(_ result: FaritoneInteractionResult, audio: AutoStoryAudio) {
        guard result.ready, !result.voice.isEmpty else {
            if pending != nil { audio.report("当前没有等待选项") }
            pending = nil
            return
        }
        if pending?.token != result.voice { pending = (result.voice, .now, result.advance) }
    }

    func permission(audio: AutoStoryAudio, maximum: Duration) -> String {
        guard let pending else { return "" }
        switch audio.waitResult(since: pending.since, maximum: maximum,
                                speechStartGrace: .seconds(pending.advance ? 1 : 5)) {
        case .waiting(let reason):
            audio.report(reason)
            return ""
        case .unavailable:
            audio.report("无法读取游戏音频，使用固定延迟")
            return pending.token
        case .done: return pending.token
        }
    }
}
