import Foundation

/// 使用短小的合成谱验证时间、和弦及异常输入，无需启动游戏或提交按键。
@main enum InstrumentScoreChecks {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        func read(_ text: String) throws -> InstrumentScore {
            let url = root.appendingPathComponent("曲谱.json")
            try Data(text.utf8).write(to: url)
            return try InstrumentScore.read(url)
        }
        let score = try read(#"{"notes":"(QA)[4]|@[4]Z[8-*]"}"#)
        precondition(score.duration == 1375 && score.frames.map(\.keys) == ["AQ", "", "Z", ""])
        let tempo = try read(#"{"notes":[{"note":"@","type":60,"spl":"%"},{"note":"Z","type":4}]}"#)
        precondition(tempo.duration == 1000)
        let keys = try read(#"{"type":"keyboard","notes":"(QZ)-[AS] D"}"#)
        precondition(keys.duration == 2500 && keys.frames[0].keys == "ZQ" && keys.frames.contains { $0.ms == 1250 && $0.keys == "S" })
        let tick = try read(#"{"tick":{"unit":"frame","text":"AZ[2]5D"},"capture":{"duration_ms":1000,"frames":11}}"#)
        precondition(tick.duration == 530 && tick.frames[1].ms == 200)
        let explicit = try read(#"{"type":"midi","notes":"DAZ0|UAZ480|*60|DA0|UA480"}"#)
        precondition(explicit.duration == 1500 && explicit.frames[1].ms == 470)
        let midi = root.appendingPathComponent("test.mid")
        try Data([77,84,104,100,0,0,0,6,0,0,0,1,1,224,77,84,114,107,0,0,0,13,0,144,60,96,131,96,128,60,0,0,255,47,0]).write(to: midi)
        let binary = try InstrumentScore.read(midi)
        precondition(binary.frames.first?.keys == "A" && binary.duration == 500)
        precondition(binary.channels.count == 1 && binary.channels.first?.low == 60 && binary.ratio == 1)
        let octave = try InstrumentScore.read(midi, options: .init(transpose: 12))
        precondition(octave.frames.first?.keys == "Q")
        let remap = InstrumentScore.Mapping(notes: Array(InstrumentScore.Mapping.standard.reversed()), exact: true)
        let custom = try InstrumentScore.read(midi, options: .init(profiles: ["风物之诗琴": remap]))
        precondition(custom.frames.first?.keys == "J")
        let muted = try? InstrumentScore.read(midi, options: .init(disabled: [0]))
        precondition(muted == nil)
        for bad in [#"{}"#, #"{"notes":"Q[0]"}"#, #"{"type":"keyboard","notes":"[Q"}"#, #"{"tick":"A[50"}"#] {
            precondition((try? read(bad)) == nil)
        }
        print("原琴、键谱、mo-Tick、MIDI JSON、二进制 MIDI 和异常输入通过")
    }
}
