import Foundation
import AudioToolbox

/// 自由演奏谱。所有时间为相对开头的毫秒，播放时不累加休眠误差。
struct InstrumentScore: Sendable, Identifiable {
    struct Note: Sendable {
        let key: Character
        let start: Double
        var end: Double
    }
    struct Frame: Sendable {
        let ms: Int
        let keys: String
    }
    let id: URL
    let name, author, instrument, format: String
    let frames: [Frame]
    let duration: Int
    var bpm = 120.0
    var ratio = 1.0
    var channels = [Channel]()

    /// MIDI 文件中的轨道音域和可映射比例。
    struct Channel: Sendable {
        let index, low, high: Int
        let ratio: Double
    }

    /// 乐器档案使用原版低、中、高三排顺序。鼓类保留精确音高。
    struct Mapping: Codable, Sendable {
        static let standard = [48,50,52,53,55,57,59,60,62,64,65,67,69,71,72,74,76,77,79,81,83]
        var notes = standard
        var exact: Bool

        func key(_ value: Int) -> Character? {
            var pitch = value
            if !exact, let low = notes.min(), let high = notes.max() {
                while pitch < low { pitch += 12 }
                while pitch > high { pitch -= 12 }
            }
            guard let index = notes.firstIndex(of: pitch), index < keys.count else { return nil }
            return keys[keys.index(keys.startIndex, offsetBy: index)]
        }
    }

    struct Options: Sendable {
        var transpose = 0
        var disabled = Set<Int>()
        var profiles = [String: Mapping]()

        func mapping(_ name: String) -> Mapping {
            profiles[name] ?? Mapping(exact: ["绮筵之鼓", "聚聚鼓"].contains(name))
        }
    }
    /// 对齐 InstrumentProfileService 的内置名称和鼓类精确映射。
    static let instruments = ["风物之诗琴", "老旧的诗琴", "镜花之琴", "谐律键琴", "跃律琴",
                              "悠可琴", "晚风圆号", "余音", "绮筵之鼓", "聚聚鼓"]
    static let keys = "ZXCVBNMASDFGHJQWERTYU"

    /// 同键连击留出松键间隙，和弦合并为一次完整键位状态。
    static func timeline(_ notes: [Note]) throws -> [Frame] {
        guard !notes.isEmpty, notes.count <= 150_000 else { throw MapRouteError("没有可演奏的音符，或音符过多。") }
        var changes = [Int: [Character: Bool]]()
        for (key, values) in Dictionary(grouping: notes, by: \.key) {
            var last = -1
            for note in values.sorted(by: { $0.start > $1.start }) {
                guard note.start >= 0, note.end >= note.start, note.end <= 86_400_000 else { throw MapRouteError("音符时间超出范围。") }
                let start = Int(note.start.rounded())
                if start == last { continue }
                var end = max(start + 30, Int(note.end.rounded()))
                if last > start { end = min(end, max(start + 1, last - min(30, (last - start) / 2))) }
                changes[start, default: [:]][key] = true
                changes[end, default: [:]][key] = false
                last = start
            }
        }
        var held = Set<Character>()
        return changes.keys.sorted().map { time in
            for (key, down) in changes[time]! {
                if down { held.insert(key) } else { held.remove(key) }
            }
            return Frame(ms: time, keys: keys.filter { held.contains($0) })
        }
    }

    /// 用系统 MIDI 速度轨把拍数转换成秒，按原版标准 21 键映射自然音。
    private static func midi(_ url: URL, output: String, options: Options) throws -> Self {
        var sequence: MusicSequence?
        guard NewMusicSequence(&sequence) == noErr, let sequence else { throw MapRouteError("无法创建 MIDI 序列。") }
        defer { DisposeMusicSequence(sequence) }
        guard MusicSequenceFileLoad(sequence, url as CFURL, .midiType, []) == noErr else { throw MapRouteError("MIDI 文件无效。") }
        let mapping = options.mapping(output)
        var channels = [Channel](), active = 0
        var firstBeat = 0.0
        MusicSequenceGetSecondsForBeats(sequence, 1, &firstBeat)
        var count: UInt32 = 0
        MusicSequenceGetTrackCount(sequence, &count)
        var notes = [Note]()
        for index in 0..<count {
            var track: MusicTrack?
            var iterator: MusicEventIterator?
            guard MusicSequenceGetIndTrack(sequence, index, &track) == noErr, let track,
                  NewMusicEventIterator(track, &iterator) == noErr, let iterator else { continue }
            defer { DisposeMusicEventIterator(iterator) }
            var pitches = [Int](), mapped = 0
            var valid = DarwinBoolean(false)
            while MusicEventIteratorHasCurrentEvent(iterator, &valid) == noErr && valid.boolValue {
                var beat = MusicTimeStamp(0), type = MusicEventType(0), size: UInt32 = 0
                var data: UnsafeRawPointer?
                guard MusicEventIteratorGetEventInfo(iterator, &beat, &type, &data, &size) == noErr else { break }
                if type == kMusicEventType_MIDINoteMessage, let data, size >= MemoryLayout<MIDINoteMessage>.size {
                    let event = data.loadUnaligned(as: MIDINoteMessage.self)
                    var start = 0.0, end = 0.0
                    if event.velocity > 0 {
                        pitches.append(Int(event.note))
                    }
                    if let key = mapping.key(Int(event.note) + options.transpose), event.velocity > 0,
                       (mapping.exact || event.channel != 9),
                       MusicSequenceGetSecondsForBeats(sequence, beat, &start) == noErr,
                       MusicSequenceGetSecondsForBeats(sequence, beat + Double(event.duration), &end) == noErr {
                        mapped += 1
                        if !options.disabled.contains(Int(index)) {
                            notes.append(Note(key: key, start: start * 1000, end: end * 1000))
                        }
                    }
                }
                if MusicEventIteratorNextEvent(iterator) != noErr { break }
            }
            if let low = pitches.min(), let high = pitches.max() {
                channels.append(Channel(index: Int(index), low: low, high: high, ratio: Double(mapped) / Double(pitches.count)))
                if !options.disabled.contains(Int(index)) { active += pitches.count }
            }
        }
        let frames = try timeline(notes)
        return Self(id: url, name: url.deletingPathExtension().lastPathComponent, author: "未知作者", instrument: output,
                    format: "MIDI", frames: frames, duration: frames.last!.ms, bpm: firstBeat > 0 ? 60 / firstBeat : 120,
                    ratio: Double(notes.count) / Double(max(1, active)), channels: channels)
    }

    /// 没有指定输出时沿用内置谱面乐器，未知名称和内置试音使用标准琴键。
    static func defaultOutput(for source: String) -> String {
        instruments.contains(source) ? source : "风物之诗琴"
    }

    /// 曲库扫描与正式播放共用解析入口。
    static func read(_ url: URL, output requested: String? = nil, options: Options = Options()) throws -> Self {
        let invalid = MapRouteError("曲谱格式或时值无效。")
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 8_388_608 else { throw invalid }
        let title = url.deletingPathExtension().lastPathComponent
        if url.pathExtension.lowercased() != "json" {
            return try midi(url, output: requested ?? "风物之诗琴", options: options)
        }
        typealias Object = [String: Any]
        guard let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? Object else { throw invalid }
        func number(_ raw: Any?, _ fallback: Double = 0) -> Double {
            guard let raw else { return fallback }
            return Double(String(describing: raw)) ?? .nan
        }
        var bpm = number(json["bpm"], 120), time = 0.0
        guard bpm > 0, bpm.isFinite else { throw invalid }
        let originalBpm = bpm
        var notes = [Note](), held = [Character: Double]()
        func add(_ chord: String, _ at: Double, _ duration: Double) throws {
            guard at >= 0, duration >= 0, at + duration <= 86_400_000, notes.count < 150_000 else { throw invalid }
            for key in Set(chord.uppercased()) where keys.contains(key) {
                notes.append(Note(key: key, start: at, end: at + duration))
            }
        }
        func edge(_ chord: String, down: Bool) throws {
            for key in Set(chord.uppercased()) where keys.contains(key) {
                if let start = held.removeValue(forKey: key) { try add(String(key), start, time - start) }
                if down { held[key] = time }
            }
        }
        let text = json["notes"] as? String ?? ""
        let type = (json["type"] as? String)?.lowercased() ?? (json["tick"] == nil ? "yuanqin" : "motick")
        let format: String
        switch type {
        case "yuanqin":
            format = "原琴 JSON"
            var tokens = [(String, Double, String)]()
            if let rows = json["notes"] as? [Object] {
                for row in rows {
                    guard let key = row["note"] as? String else { throw invalid }
                    tokens.append((key, number(row["type"]), row["spl"] as? String ?? "none"))
                }
            } else {
                var source = text[...]
                while let c = source.popFirst() {
                    if c.isWhitespace || c == "|" { continue }
                    var key = String(c)
                    if c == "(" {
                        guard let close = source.firstIndex(of: ")") else { throw invalid }
                        key = String(source[..<close])
                        source = source[source.index(after: close)...]
                    }
                    guard source.popFirst() == "[", let close = source.firstIndex(of: "]") else { throw invalid }
                    let value = source[..<close].split(separator: "-", maxSplits: 1)
                    guard let first = value.first else { throw invalid }
                    tokens.append((key, Double(first) ?? 0, value.count == 2 ? String(value[1]) : (first == "^" || first == "&" ? String(first) : "none")))
                    source = source[source.index(after: close)...]
                }
            }
            let denominator = Double((json["time_signature"] as? String ?? "4/4").split(separator: "/").last ?? "4") ?? 4
            var i = 0
            while i < tokens.count {
                let (key, length, special) = tokens[i]
                i += 1
                if special == "^" || special == "&" {
                    try edge(key, down: special == "^")
                    if special == "&" { time += 30 }
                    continue
                }
                guard length > 0, length.isFinite else { throw invalid }
                if special == "%" { bpm = length; continue }
                let beat = 60000 / bpm
                var duration = beat * denominator / length
                if special.contains(".") {
                    let start = i - 1
                    var weights = [Double]()
                    repeat {
                        let index = start + weights.count
                        guard index < tokens.count else { throw invalid }
                        let parts = tokens[index].2.split(separator: ".")
                        guard parts.count == 2, let weight = Double(parts[0]), weight > 0, ["3","6","$"].contains(parts[1]) else { throw invalid }
                        weights.append(1 / weight)
                    } while !tokens[start + weights.count - 1].2.hasSuffix("$")
                    let total = weights.reduce(0,+)
                    for (offset, weight) in weights.enumerated() {
                        let span = duration * weight / total
                        try add(tokens[start + offset].0, time, span)
                        time += span
                    }
                    i = start + weights.count
                    continue
                }
                if special == "#" { duration = beat / 16 }
                else {
                    if special == "*" { duration *= 1.5 }
                    let grace = Double(tokens[i...].prefix { $0.2 == "#" }.count) * beat / 16
                    if grace < duration { duration -= grace }
                }
                try add(key, time, duration)
                time += duration
            }
        case "midi":
            format = "MIDI JSON"
            let ticks = number(json["ticks"], 480)
            guard ticks > 0 else { throw invalid }
            for raw in text.split(separator: "|") {
                let part = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if part.first == "*" {
                    guard let speed = Double(part.dropFirst()), speed > 0 else { throw invalid }
                    bpm = speed
                    continue
                }
                let chord = part.dropFirst().prefix { $0.isLetter || $0 == "@" }
                guard let op = part.first, op == "D" || op == "U", !chord.isEmpty,
                      let delta = UInt64(part.dropFirst(chord.count + 1)) else { throw invalid }
                time += Double(delta) * 60000 / (bpm * ticks)
                try edge(String(chord), down: op == "D")
            }
        case "motick", "mo_tick", "mo-tick", "tick", "yqrec":
            format = "mo-Tick"
            let tick = json["tick"] as? Object
            var scale = 1.0
            switch (tick?["unit"] as? String ?? "ms").lowercased() {
            case "frame", "frames":
                let capture = json["capture"] as? Object
                scale = number(capture?["duration_ms"]) / (number(capture?["frames"]) - 1)
                guard scale > 0, scale.isFinite else { throw invalid }
            case "ms", "millisecond", "milliseconds": break
            default: throw invalid
            }
            var source = (tick?["text"] as? String ?? json["tick"] as? String ?? "")[...]
            while !source.isEmpty {
                source = source.drop(while: \.isWhitespace)
                if source.isEmpty { break }
                let gap = source.prefix(while: \.isNumber)
                source = source.dropFirst(gap.count).drop(while: \.isWhitespace)
                let chord = source.prefix(while: \.isLetter)
                guard !chord.isEmpty else { throw invalid }
                source = source.dropFirst(chord.count).drop(while: \.isWhitespace)
                time += (gap.isEmpty ? 0 : number(gap)) * scale
                var sustain = 30.0
                if source.first == "[" {
                    guard let end = source.firstIndex(of: "]") else { throw invalid }
                    sustain = max(30, number(source[..<end].dropFirst()) * scale)
                    source = source[source.index(after: end)...]
                }
                try add(String(chord), time, sustain)
            }
        case "keyboard":
            format = "网络键谱"
            var source = text.replacingOccurrences(of: " ", with: "0").filter { !"/>\r\n".contains($0) }[...]
            func group(_ close: Character?, depth: Int) throws -> [(Character, Double, Double)] {
                guard depth < 32 else { throw invalid }
                var result = [(Character, Double, Double)](), offset = 0.0
                while let ch = source.popFirst() {
                    if ch == close { return result }
                    guard !")]}-".contains(ch) else { throw invalid }
                    let end: Character? = ["(":")","[":"]","{":"}"][ch]
                    let children = try end.map { try group($0, depth: depth + 1) } ?? [(ch, 0, 1)]
                    var length = 1.0
                    while source.first == "-" { source.removeFirst(); length += 1 }
                    let start = close == nil || close == "]" ? offset : 0
                    let span = close == nil ? length : 1
                    for (key, pos, duration) in children { result.append((key, start + pos * span, duration * span)) }
                    offset += span
                    if close == nil { time = offset * 60000 / bpm }
                    if close == "]", source.first == "]" {
                        result = result.map { ($0.0, $0.1 / offset, $0.2 / offset) }
                    }
                }
                guard close == nil else { throw invalid }
                return result
            }
            for (key, pos, duration) in try group(nil, depth: 0) {
                try add(String(key), pos * 60000 / bpm, duration * 60000 / bpm)
            }
        default: throw invalid
        }
        guard held.isEmpty, time.isFinite, (0...86_400_000).contains(time) else { throw invalid }
        let sourceName = (json["instrument"] as? Object)?["name"] as? String ?? json["instrument"] as? String ?? "风物之诗琴"
        // 游戏物品名含直角引号，乐器档案和自定义映射使用不带引号的名称。
        let instrument = sourceName == "「余音」" ? "余音" : sourceName
        let output = requested ?? defaultOutput(for: instrument)
        let source = options.mapping(instrument)
        let target = options.mapping(output)
        let pitches = Dictionary(uniqueKeysWithValues: zip(keys, source.notes))
        let mapped = instrument == output && options.transpose == 0 ? notes : notes.compactMap { note -> Note? in
            guard let pitch = pitches[note.key], let key = target.key(pitch + options.transpose) else { return nil }
            return Note(key: key, start: note.start, end: note.end)
        }
        let frames = try timeline(mapped)
        return Self(id: url, name: json["name"] as? String ?? title, author: json["author"] as? String ?? "未知作者",
                    instrument: instrument, format: format, frames: frames, duration: max(Int(time), frames.last!.ms),
                    bpm: originalBpm, ratio: Double(mapped.count) / Double(notes.count))
    }
}
