import Foundation

/// 对齐原版默认设置。只从按下沿取音，长音跨帧保持时不重复计数。
struct InstrumentGuide {
    struct Press {
        let ms: Int
        var keys: Set<Character>
    }

    let presses: [Press]
    private(set) var index: Int
    private(set) var mistakes = 0
    private(set) var early = false
    /// 和弦未按齐就松键时，通知显示层整组重播一次。
    private(set) var restartChord = false
    private var previous: Set<Character> = []
    private var accepted: Set<Character> = []
    private var cooldown = ContinuousClock.now
    private let size = 5

    init(_ score: InstrumentScore, from offset: Int) {
        var result = [Press]()
        var held = Set<Character>()
        for frame in score.frames {
            let next = Set(frame.keys)
            let down = next.subtracting(held)
            held = next
            guard !down.isEmpty else { continue }
            if let last = result.last, frame.ms - last.ms <= 25, last.keys.isDisjoint(with: down) {
                result[result.count - 1].keys.formUnion(down)
            } else {
                result.append(Press(ms: frame.ms, keys: down))
            }
        }
        presses = result
        index = result.firstIndex { $0.ms >= offset } ?? max(0, result.count - 1)
    }

    var finished: Bool { index >= presses.count }
    var position: Int { finished ? 0 : presses[index].ms }
    /// 和弦只显示整组。单音连按仍需先松键再点亮。
    var lights: String {
        guard !finished else { return "" }
        let keys = presses[index].keys
        if keys.count > 1 { return InstrumentScore.keys.filter(keys.contains) }
        return keys.isDisjoint(with: previous) ? prompt : ""
    }

    var prompt: String {
        guard !finished else { return "" }
        return InstrumentScore.keys.filter { presses[index].keys.contains($0) && !accepted.contains($0) }
    }
    var status: String {
        guard !finished else { return "跟弹完成" }
        let prefix = prompt.contains(where: previous.contains) ? "请先松键" : early ? "按顺序" : "第 \(index / size + 1)/\((presses.count + size - 1) / size) 段"
        return "\(prefix) · \(prompt) · 错 \(mistakes)"
    }

    /// 按住上一拍不算新输入。和弦需要同时按齐，抢拍不清段，错键只回到本段开头。
    mutating func update(_ held: Set<Character>, now: ContinuousClock.Instant = .now) {
        let down = held.subtracting(previous)
        previous = held
        restartChord = !accepted.isSubset(of: held)
        accepted.formIntersection(held)
        guard !finished, now >= cooldown, !down.isEmpty else { return }
        let expected = presses[index].keys
        let extra = down.subtracting(expected)
        let start = index / size * size
        let end = min(start + size, presses.count)
        early = !extra.isEmpty
        if extra.contains(where: { key in !presses[(index+1)..<end].contains { $0.keys.contains(key) } }) {
            index = start
            accepted.removeAll()
            early = false
            mistakes += 1
            cooldown = now + .milliseconds(600)
            return
        }
        accepted.formUnion(down.intersection(expected))
        if accepted == expected {
            index += 1
            accepted.removeAll()
            early = false
        }
    }
}
