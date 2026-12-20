import AppKit
import Observation

/// 曲库只保留元数据，播放前重新读取选中的谱面。
@MainActor @Observable final class InstrumentPlayer {
    struct Track: Identifiable, Sendable {
        let id: URL
        let name, author, format, instrument: String
        let duration: Int
        let ratio: Double
        let channels: [InstrumentScore.Channel]
        let error: String?

        init(invalid url: URL, reason: String) {
            id = url
            name = url.deletingPathExtension().lastPathComponent
            author = "未知作者"
            instrument = "—"
            format = url.pathExtension.uppercased()
            duration = 0
            ratio = 0
            channels = []
            error = reason
        }

        init(_ score: InstrumentScore) {
            id = score.id
            name = score.name
            author = score.author
            format = score.format
            instrument = score.instrument
            duration = score.duration
            ratio = score.ratio
            channels = score.channels
            error = nil
        }
    }

    /// 原创键位检查，覆盖三个音区、同键连击、休止与和弦。
    nonisolated static let demo = InstrumentScore(
        id: URL(string: "betterfi://instrument/check")!, name: "试音 · 三个音区", author: "BetterFI",
        instrument: "通用", format: "内置",
        frames: [(0,"Z"),(250,""),(400,"A"),(650,""),(800,"Q"),(1050,""),(1200,"Q"),(1450,""),
                 (1800,"ZCB"),(2400,""),(2600,"ADG"),(3200,""),(3400,"QET"),(4300,""),
                 (4700,"ZAQ"),(5900,"")].map { .init(ms: $0.0, keys: $0.1) }, duration: 6000)

    var folder = UserDefaults.standard.url(forKey: "Instrument.Folder")
    /// 保存每首曲目的移调和轨道，乐器键表按档案共享。
    struct Preference: Codable, Sendable {
        var output: String
        var transpose = 0
        var disabled = Set<Int>()
    }
    private var preferences = (UserDefaults.standard.data(forKey: "Instrument.Items").flatMap {
        try? JSONDecoder().decode([String: Preference].self, from: $0)
    }) ?? [:]
    private var profiles = (UserDefaults.standard.data(forKey: "Instrument.Profiles").flatMap {
        try? JSONDecoder().decode([String: InstrumentScore.Mapping].self, from: $0)
    }) ?? [:]
    /// 保留历史目录，重名时展示完整路径。
    var history = UserDefaults.standard.stringArray(forKey: "Instrument.History") ?? []
    /// 开启后允许从大世界、背包或乐器页准备目标乐器。
    var autoEquip = UserDefaults.standard.bool(forKey: "Instrument.AutoEquip") {
        didSet { UserDefaults.standard.set(autoEquip, forKey: "Instrument.AutoEquip") }
    }
    var useBpm = UserDefaults.standard.bool(forKey: "Instrument.UseBpm") {
        didSet { UserDefaults.standard.set(useBpm, forKey: "Instrument.UseBpm") }
    }
    var bpm = min(1000, max(1, UserDefaults.standard.object(forKey: "Instrument.Bpm") as? Int ?? 120)) {
        didSet { UserDefaults.standard.set(bpm, forKey: "Instrument.Bpm") }
    }
    var tracks = [Track]()
    var selection: URL = demo.id
    var instrumentFilter = "全部乐器"
    var historyTitles: [String] {
        let names = history.map { URL(fileURLWithPath: $0).lastPathComponent }
        return zip(names, history).map { name, path in
            names.filter { $0 == name }.count == 1 && name != "内置试音" ? name : path
        } + ["内置试音"]
    }
    var folderName: String {
        if let path = folder?.path, let index = history.firstIndex(of: path) { return historyTitles[index] }
        return tracks.isEmpty ? "" : "内置试音"
    }
    var preference: Preference {
        get {
            if let saved = preferences[selection.path] { return saved }
            let fallback = UserDefaults.standard.string(forKey: "Instrument.Output")
            let source = current?.instrument ?? ""
            return Preference(output: fallback ?? InstrumentScore.defaultOutput(for: source))
        }
        set {
            preferences[selection.path] = newValue
            UserDefaults.standard.set(try? JSONEncoder().encode(preferences), forKey: "Instrument.Items")
        }
    }
    var mapping: InstrumentScore.Mapping {
        get { profiles[preference.output] ?? InstrumentScore.Mapping(exact: ["绮筵之鼓", "聚聚鼓"].contains(preference.output)) }
        set { profiles[preference.output] = newValue }
    }
    func saveMapping() {
        UserDefaults.standard.set(try? JSONEncoder().encode(profiles), forKey: "Instrument.Profiles")
    }

    static func time(_ ms: Int) -> String {
        ms >= 3_600_000 ? String(format: "%02d:%02d:%02d", ms / 3600000, ms / 60000 % 60, ms / 1000 % 60)
            : String(format: "%02d:%02d", ms / 60000, ms / 1000 % 60)
    }
    var search = ""
    var filter = "全部格式"
    var mode = "顺序播放"
    /// 跟弹只监听真人输入，独立于自动演奏的后台设置。
    var guided = false
    var guideStatus = ""
    var position = 0
    var running = false
    var scanning = false
    var message = ""
    var scanStatus = ""
    private var loaded = false
    var current: Track? { tracks.first { $0.id == selection } }
    var visible: [Track] {
        tracks.filter { track in
            (filter == "全部格式" || track.format == filter) &&
            (instrumentFilter == "全部乐器" || track.instrument == instrumentFilter) &&
            (search.isEmpty || [track.name, track.author, track.instrument, track.id.path].contains {
                $0.localizedCaseInsensitiveContains(search)
            })
        }
    }

    func loadOnce() {
        if !loaded, let folder { switchFolder(folder) }
        else if !loaded, UserDefaults.standard.bool(forKey: "Instrument.Demo") { switchFolder(nil) }
        loaded = true
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = folder
        panel.prompt = "选择曲谱目录"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        switchFolder(url)
    }

    /// 历史记录只保存路径，移除时不删除目录或谱面。
    func switchFolder(_ url: URL?) {
        guard !running, !scanning else { return }
        folder = url
        if let url {
            history.removeAll { $0 == url.path }
            history.insert(url.path, at: 0)
            UserDefaults.standard.set(history, forKey: "Instrument.History")
        }
        UserDefaults.standard.set(url, forKey: "Instrument.Folder")
        UserDefaults.standard.set(url == nil, forKey: "Instrument.Demo")
        position = 0
        filter = "全部格式"
        instrumentFilter = "全部乐器"
        search = ""
        if url == nil {
            tracks = [Track(Self.demo)]
            selection = Self.demo.id
        } else { refresh() }
    }

    func removeHistory() {
        guard let folder, !running, !scanning else { return }
        history.removeAll { $0 == folder.path }
        UserDefaults.standard.set(history, forKey: "Instrument.History")
        if let path = history.first(where: { FileManager.default.fileExists(atPath: $0) }) {
            switchFolder(URL(fileURLWithPath: path))
        } else {
            self.folder = nil
            UserDefaults.standard.removeObject(forKey: "Instrument.Folder")
            tracks = []
            position = 0
            scanStatus = ""
        }
    }

    /// 跳过符号链接、包和不可访问目录，避免目录循环。
    nonisolated static func scan(_ root: URL, output: String?, preferences: [String: Preference] = [:],
                                 profiles: [String: InstrumentScore.Mapping] = [:]) -> ([Track], Int) {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isSymbolicLinkKey, .isRegularFileKey]
        var result = [Track](), skipped = 0
        guard let files = fm.enumerator(at: root, includingPropertiesForKeys: keys,
                                        options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return ([], 0) }
        for case let url as URL in files {
            guard ["json", "mid", "midi"].contains(url.pathExtension.lowercased()),
                  let info = try? url.resourceValues(forKeys: Set(keys)),
                  info.isRegularFile == true, info.isSymbolicLink != true else { continue }
            let pref = preferences[url.path]
            let options = InstrumentScore.Options(transpose: pref?.transpose ?? 0, disabled: pref?.disabled ?? [], profiles: profiles)
            do { result.append(Track(try InstrumentScore.read(url, output: pref?.output ?? output, options: options))) }
            catch {
                result.append(Track(invalid: url, reason: error.localizedDescription))
                skipped += 1
            }
        }
        return (result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }, skipped)
    }

    func refresh() {
        guard let folder, !scanning, !running else { return }
        scanning = true
        let profile = UserDefaults.standard.string(forKey: "Instrument.Output")
        let saved = preferences, tables = profiles
        Task {
            let (items, skipped) = await Task.detached(priority: .utility) {
                Self.scan(folder, output: profile, preferences: saved, profiles: tables)
            }.value
            tracks = items
            if !tracks.contains(where: { $0.format == filter }) { filter = "全部格式" }
            if !tracks.contains(where: { $0.instrument == instrumentFilter }) { instrumentFilter = "全部乐器" }
            if current == nil, let first = visible.first(where: { $0.error == nil }) ?? visible.first { select(first) }
            position = min(position, current?.duration ?? 0)
            scanStatus = items.isEmpty ? "目录中没有可用曲谱" : "共 \(items.count) 首，\(skipped) 首解析失败"
            scanning = false
        }
    }

    func select(_ track: Track) {
        guard !running else { return }
        selection = track.id
        position = 0
        message = "已选择「\(track.name)」"
    }

    func move(_ step: Int) {
        let list = visible.filter { $0.error == nil }
        guard !running, !list.isEmpty else { return }
        let index = list.firstIndex { $0.id == selection } ?? (step > 0 ? -1 : 0)
        select(list[(index + step + list.count) % list.count])
    }

    /// 调度使用绝对时间，跳过过期帧，长音每 180 毫秒续期。
    static func perform(_ score: InstrumentScore, from offset: Int, speed: Double = 1,
                        check: () throws -> Void, progress: (Int) -> Void,
                        send: (String) async throws -> Void) async throws {
        let origin = ContinuousClock.now - .milliseconds(Double(offset) / speed)
        var index = 0, sent: String?, renewal = 0, nextProgress = 0
        while true {
            try Task.checkCancellation()
            try check()
            let elapsed = Int(((ContinuousClock.now - origin) / .milliseconds(1)) * speed)
            while index < score.frames.count && score.frames[index].ms <= elapsed { index += 1 }
            let keys = index == 0 ? "" : score.frames[index - 1].keys
            if elapsed >= nextProgress {
                progress(min(elapsed, score.duration))
                nextProgress = elapsed + 80
            }
            if keys != sent || elapsed >= renewal {
                try await send(keys)
                sent = keys
                renewal = elapsed + Int(180 * speed)
            }
            if elapsed >= score.duration { break }
            let next = index < score.frames.count ? score.frames[index].ms : score.duration
            try await Task.sleep(until: origin + .milliseconds(Double(min(next, elapsed + max(1, Int(35 * speed)), renewal)) / speed), clock: .continuous)
        }
    }

    /// 在前台按实际琴键推进，一首结束即停，不自动切歌。
    private func practice(_ score: InstrumentScore, client: FaritoneRouteTelemetry,
                          check: @escaping @MainActor @Sendable () throws -> Void) async throws {
        let offset = position
        var guide = await Task.detached(priority: .userInitiated) {
            InstrumentGuide(score, from: offset)
        }.value
        guard !guide.finished else { throw MapRouteError("没有可跟弹的音符。") }
        defer { guideStatus = "" }
        var last = ""
        var displayedIndex = guide.index
        var next = ContinuousClock.now
        while !guide.finished {
            try check()
            if position != guide.position { position = guide.position }
            let status = guide.status
            if guideStatus != status { guideStatus = status }
            let lights = guide.lights
            // 重播时先清掉整组，下一次请求在同一游戏帧点亮所有目标键。
            // 新和弦与上一拍共享按键时也要重置，避免保留上拍的闪烁相位。
            if lights.count > 1 && (guide.restartChord ||
                (displayedIndex != guide.index && last.contains(where: lights.contains))) {
                try await client.instrumentGuide("", check: check)
                last = ""
            }
            displayedIndex = guide.index
            if last != lights || .now >= next {
                last = lights
                try await client.instrumentGuide(last, check: check)
                next = .now + .milliseconds(250)
            }
            try await Task.sleep(for: .milliseconds(8))
            try check()
            let held = Set(InstrumentKeyboard.codes.compactMap { key, code in
                CGEventSource.keyState(.hidSystemState, key: code) ? key : nil
            })
            guide.update(held)
        }
        try await client.instrumentGuide("", check: check)
        message = "跟弹完成，错键 \(guide.mistakes) 次"
        position = 0
    }

    /// 后台演奏只通过插件下发，前台模式切出时保留进度。
    func play(in app: NSRunningApplication, native: Bool, background: @escaping @MainActor @Sendable () -> Bool) async throws {
        let practiceMode = guided
        guard native || !practiceMode else { throw MapRouteError("原生琴键提示需要 Faritone。") }
        let client = FaritoneRouteTelemetry()
        let pid = app.processIdentifier
        let check: @MainActor @Sendable () throws -> Void = {
            try Task.checkCancellation()
            guard !app.isTerminated else { throw MapRouteError("原神已退出，演奏结束。") }
            guard (native && !practiceMode && background()) || PlayCoverGame.isForeground(app) else { throw MapRouteError("原神已失焦，演奏暂停。") }
        }
        let keyboard = InstrumentKeyboard(app: app)
        defer { keyboard.release() }
        do {
            if native {
                guard try await client.connectControl(expectedPID: pid, requiring: practiceMode ? ["instrument.guide"] : ["instrument.keys"]) else {
                    throw MapRouteError("请更新支持自由演奏的 Faritone。")
                }
                if !autoEquip && !practiceMode {
                    do {
                        try await client.instrumentKeys("", background: background(), check: check)
                    } catch let error as FaritoneRouteTelemetry.Failure where error.message.contains("E_NOT_READY") {
                        throw MapRouteError("未确认乐器页。请开启播放栏的「自动换装」，或手动打开乐器后再播放。")
                    }
                }
            }
            // 一次播放沿用启动时的换装设置，相邻同乐器曲目复用演奏页。
            let switching = native && autoEquip
            var equipped: String?
            let queue = visible.filter { $0.id != Self.demo.id && $0.error == nil }
            while let track = current {
                try check()
                let pref = preference
                let options = InstrumentScore.Options(transpose: pref.transpose, disabled: pref.disabled, profiles: profiles)
                let score = try await Task.detached(priority: .userInitiated) {
                    track.id == Self.demo.id ? Self.demo : try InstrumentScore.read(track.id, output: pref.output, options: options)
                }.value
                if switching && pref.output != equipped {
                    // 后台换曲时等待用户切回，避免主动抢走其他窗口的焦点。
                    if equipped != nil {
                        try await client.instrumentKeys("", background: background(), check: check)
                        message = "请切回原神，等待更换为「\(pref.output)」…"
                        while !PlayCoverGame.isForeground(app) {
                            try check()
                            try await Task.sleep(for: .milliseconds(200))
                        }
                    }
                    message = "正在装备「\(pref.output)」…"
                    try await client.equipInstrument(pref.output) {
                        try Task.checkCancellation()
                        guard !app.isTerminated, PlayCoverGame.isForeground(app) else { throw MapRouteError("换装时原神已失焦。") }
                    }
                    if !practiceMode { try await client.instrumentKeys("", background: background(), check: check) }
                    equipped = pref.output
                }
                if position >= score.duration { position = 0 }
                if practiceMode {
                    try await practice(score, client: client, check: check)
                    await client.close()
                    return
                }
                message = "正在演奏「\(track.name)」"
                let speed = useBpm ? min(10, max(0.1, Double(bpm) / score.bpm)) : 1
                try await Self.perform(score, from: position, speed: speed, check: check, progress: { self.position = $0 }) { keys in
                    if native { try await client.instrumentKeys(keys, background: background(), check: check) }
                    else { try keyboard.apply(keys) }
                }
                position = 0
                guard track.id != Self.demo.id, let index = queue.firstIndex(where: { $0.id == track.id }) else { break }
                if mode == "随机播放" { selection = queue.filter { $0.id != track.id }.randomElement()?.id ?? track.id }
                else if mode != "单曲循环" {
                    guard index + 1 < queue.count else { break }
                    selection = queue[index + 1].id
                }
                try await Task.sleep(for: .milliseconds(300))
            }
            message = "演奏结束"
        } catch {
            await client.close()
            throw error
        }
        await client.close()
    }
}

/// 原版方案限定前台 21 键。Faritone 演奏不会调用 Quartz 输入。
@MainActor private final class InstrumentKeyboard {
    let app: NSRunningApplication
    private var held = Set<Character>()
    static let codes = Dictionary(uniqueKeysWithValues: zip(InstrumentScore.keys,
        [6,7,8,9,11,45,46,0,1,2,3,5,4,38,12,13,14,15,17,16,32] as [CGKeyCode]))
    init(app: NSRunningApplication) { self.app = app }

    private func post(_ key: Character, down: Bool) throws {
        guard !app.isTerminated, let code = Self.codes[key],
              let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else {
            throw MapRouteError("原神已退出或无法创建乐器按键。")
        }
        event.flags = []
        event.setIntegerValueField(.eventSourceUserData, value: PlayCoverGame.syntheticInputTag)
        if PlayCoverGame.isForeground(app) { event.post(tap: .cghidEventTap) }
        else if !down { event.postToPid(app.processIdentifier) }
        else { throw MapRouteError("原神已失焦，演奏暂停。") }
    }

    func apply(_ keys: String) throws {
        let desired = Set(keys)
        for key in held.subtracting(desired) { try post(key, down: false); held.remove(key) }
        for key in desired.subtracting(held) { try post(key, down: true); held.insert(key) }
    }

    func release() {
        for key in held { try? post(key, down: false) }
        held.removeAll()
    }
}
