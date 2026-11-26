import CoreVideo
import Foundation

/// 按 macOS 16:10 实测判定点取色，用空闲亮度和两道阈值区分音符与波动。
struct MusicNoteDetector {
    /// 同一轨道在判定线及其上下四个高度的蓝色亮度。
    struct Sample: Sendable {
        let leading: SIMD4<UInt8>
        let center: UInt8
        let trailing: SIMD4<UInt8>
    }

    /// 积累的按键状态以轨道索引区分，支持同一帧触发多键。
    enum Transition: Equatable {
        case press(Int)
        case release(Int)
    }

    /// 诊断记录直接使用状态机本帧的判定依据，避免日志与发键各算一套。
    struct Observation {
        struct Evidence {
            let leading: Bool
            let center: Bool
            let trailing: Bool
            let crossed: Bool
            let sustained: Bool
            let waitingForBody: Bool
            let fadingTogether: Bool
            let pressBelow: UInt8
            let releaseAt: UInt8
        }

        let idle: Sample
        let evidence: Evidence?
    }

    static let width = 1920
    static let height = 1200

    /// A、S、D、J、K、L 在 1920×1200 捕获帧上的实测坐标，原点在左上角。
    private static let lanePositions: [(column: Int, row: Int)] = [
        (325, 1027), (582, 1027), (836, 1030), (1088, 1030), (1339, 1028), (1591, 1030)
    ]
    private static let idleBlue: UInt8 = 220
    private static let minimumTapHold = Duration.milliseconds(14)
    /// 六十帧实机中，长音头部到主体之间最多观察到约 100 毫秒。
    private static let longHeadGrace = Duration.milliseconds(110)
    private static let sustainedAfter = Duration.milliseconds(50)
    private static let bandOffsets = SIMD4<Double>(7, 12, 22, 34)

    /// 每条轨道独立校准亮度，并记住音符跨越判定线的顺序。
    private struct Lane {
        var idle = Sample(leading: .zero, center: 0, trailing: .zero)
        var leadingAt: Duration?
        var wasTrailing = false
        var pressedAt: Duration?
        var sustained = false
        var sawBody = false
        var sawClearFrame = false
        var previousSample: Sample?

        var ready: Bool { idle.center >= MusicNoteDetector.idleBlue }

        mutating func update(_ sample: Sample, at time: Duration, displayedAt: Duration, index: Int,
                             observations: inout [Observation]?) -> Transition? {
            let previous = previousSample ?? sample
            previousSample = sample
            guard ready else {
                calibrate(with: sample, center: max(idle.center, sample.center))
                observations?.append(Observation(idle: idle, evidence: nil))
                return nil
            }

            let reference = idle
            let leading = Self.isBandCovered(sample.leading, idle: idle.leading)
            let trailing = Self.isBandCovered(sample.trailing, idle: idle.trailing)
            let pressBelow = min(MusicNoteDetector.idleBlue, idle.center - 7)
            let releaseAt = min(MusicNoteDetector.idleBlue + 3, idle.center - 2)
            let centerCovered = sample.center < pressBelow
            let centerDrop = Int(previous.center) - Int(sample.center)
            let newCenterCover = centerCovered && (previous.center >= pressBelow || centerDrop >= 12)
            let fadingTogether = Self.isFadingTogether(sample, from: previous, centerDrop: centerDrop)
            // 背景和命中特效会同时改变上下采样带。高速补判也须看到判定线变暗。
            let crossed = trailing && !wasTrailing && leadingAt.map {
                displayedAt > $0 && displayedAt - $0 <= .milliseconds(45)
            } == true && sample.center < releaseAt
            leadingAt = leading ? displayedAt : nil
            wasTrailing = trailing
            let span = Self.isCovered(sample.leading[1], idle: idle.leading[1]) &&
                Self.isCovered(sample.trailing[1], idle: idle.trailing[1])
            let longHead = centerCovered && Self.isCovered(sample.leading[2], idle: idle.leading[2]) &&
                Self.isCovered(sample.leading[3], idle: idle.leading[3])
            defer {
                let heldLong = pressedAt != nil && sustained
                observations?.append(Observation(idle: reference, evidence: .init(
                    leading: leading, center: centerCovered, trailing: trailing, crossed: crossed,
                    sustained: heldLong, waitingForBody: heldLong && !sawBody,
                    fadingTogether: fadingTogether,
                    pressBelow: pressBelow, releaseAt: releaseAt
                )))
            }

            if let pressedAt {
                let heldFor = time - pressedAt
                if sample.center < releaseAt {
                    if span || longHead || (centerCovered && heldFor >= MusicNoteDetector.sustainedAfter) {
                        sustained = true
                    }
                    if centerCovered && heldFor >= MusicNoteDetector.sustainedAfter { sawBody = true }
                    sawClearFrame = false
                    return nil
                }
                // 长音头部经过后判定线可能亮几帧。主体出现后仍用两个亮帧确认尾部。
                let confirmed = !sustained || (sawClearFrame && (sawBody || heldFor >= MusicNoteDetector.longHeadGrace))
                sawClearFrame = true
                guard confirmed, heldFor >= MusicNoteDetector.minimumTapHold else { return nil }
                self.pressedAt = nil
                return .release(index)
            }

            // 一次判定只接受新的遮挡。渐暗被略过后，仍允许新的音符在暗背景上显著遮挡判定线。
            if !fadingTogether && (newCenterCover || crossed) {
                pressedAt = time
                sustained = span || longHead || (crossed && leading)
                sawBody = false
                sawClearFrame = false
                return .press(index)
            }
            if sample.center >= releaseAt, !leading, !trailing {
                calibrate(with: sample, center: idle.center)
            }
            return nil
        }

        /// 键效消退时判定线及上下近处同步缓慢变暗，音符经过则会改变局部对比度。
        private static func isFadingTogether(_ sample: Sample, from previous: Sample, centerDrop: Int) -> Bool {
            guard (1..<12).contains(centerDrop) else { return false }
            let nearby = SIMD4(Int(previous.leading[0]) - Int(sample.leading[0]),
                               Int(previous.leading[1]) - Int(sample.leading[1]),
                               Int(previous.trailing[0]) - Int(sample.trailing[0]),
                               Int(previous.trailing[1]) - Int(sample.trailing[1]))
            return nearby.max() > 0 && nearby.min() >= max(0, centerDrop - 3) && nearby.max() <= centerDrop + 3
        }

        /// 各高度自己的背景亮度不同，分别更新参考值。
        private mutating func calibrate(with sample: Sample, center: UInt8) {
            var leading = idle.leading
            var trailing = idle.trailing
            for tap in 0..<SIMD4<UInt8>.scalarCount {
                leading[tap] = max(leading[tap], sample.leading[tap])
                trailing[tap] = max(trailing[tap], sample.trailing[tap])
            }
            idle = Sample(leading: leading, center: center, trailing: trailing)
        }

        /// 保留靠近判定线的旧阈值。更远处需要两行共同变化，抑制背景抖动。
        private static func isBandCovered(_ blue: SIMD4<UInt8>, idle: SIMD4<UInt8>) -> Bool {
            if isCovered(blue[1], idle: idle[1]) { return true }
            var covered = 0
            for tap in 0..<SIMD4<UInt8>.scalarCount where isCovered(blue[tap], idle: idle[tap]) {
                covered += 1
                if covered == 2 { return true }
            }
            return false
        }

        private static func isCovered(_ blue: UInt8, idle: UInt8) -> Bool {
            idle >= 32 && blue < idle - max(12, idle / 12)
        }
    }

    private var lanes = [Lane](repeating: Lane(), count: lanePositions.count)
    var isArmed: Bool { lanes.allSatisfy(\.ready) }
    var missingIdleLanes: [Int] { lanes.indices.filter { !lanes[$0].ready } }

    /// 已校准的轨道立即可用，并用上下两帧补足跨过中心的高速音符。
    mutating func update(samples: [Sample], at time: Duration, displayedAt: Duration? = nil) -> [Transition] {
        var observations: [Observation]?
        return update(samples: samples, at: time, displayedAt: displayedAt ?? time, observations: &observations)
    }

    /// 传入空数组时，按轨道记录本帧判定；传入 nil 时跳过记录。
    mutating func update(samples: [Sample], at time: Duration, displayedAt: Duration,
                         observations: inout [Observation]?) -> [Transition] {
        guard samples.count == lanes.count else { return [] }
        var transitions: [Transition] = []
        for index in samples.indices {
            if let transition = lanes[index].update(samples[index], at: time, displayedAt: displayedAt,
                                                    index: index, observations: &observations) {
                transitions.append(transition)
            }
        }
        return transitions
    }

    /// 一次锁定帧缓冲就读取判定线及相邻两条采样带。
    static func sample(_ buffer: CVPixelBuffer, marker: MusicPlayMarker? = nil) -> [Sample]? {
        guard CVPixelBufferGetWidth(buffer) == width, CVPixelBufferGetHeight(buffer) == height,
              CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        guard let region = gameRegion(in: bytes, bytesPerRow: bytesPerRow) else { return nil }
        if let marker, !marker.matches(bytes, stride: bytesPerRow, columns: region.columns, rows: region.rows) { return [] }
        let scaleX = Double(region.columns.count) / Double(width)
        let scaleY = Double(region.rows.count) / Double(height)
        let rows = bandOffsets * scaleY
        let deltas = SIMD4<Int>(Int(rows[0].rounded()) * bytesPerRow, Int(rows[1].rounded()) * bytesPerRow,
                               Int(rows[2].rounded()) * bytesPerRow, Int(rows[3].rounded()) * bytesPerRow)
        return lanePositions.map { point in
            let column = region.columns.lowerBound + Int((Double(point.column) * scaleX).rounded())
            let row = region.rows.lowerBound + Int((Double(point.row) * scaleY).rounded())
            let center = bytes.advanced(by: row * bytesPerRow + column * 4)
            let left = center[-4]
            let right = center[4]
            let above = center[-bytesPerRow]
            let below = center[bytesPerRow]
            let line = median(center[0], max(min(left, right), min(above, below)),
                              min(max(left, right), max(above, below)))
            return Sample(leading: band(at: center, deltas: deltas, direction: -1), center: line,
                          trailing: band(at: center, deltas: deltas, direction: 1))
        }
    }

    private static func band(at center: UnsafePointer<UInt8>, deltas: SIMD4<Int>, direction: Int) -> SIMD4<UInt8> {
        var values = SIMD4<UInt8>.zero
        for tap in 0..<SIMD4<UInt8>.scalarCount {
            let offset = direction * deltas[tap]
            values[tap] = median(center[offset - 4], center[offset], center[offset + 4])
        }
        return values
    }

    private static func median(_ first: UInt8, _ second: UInt8, _ third: UInt8) -> UInt8 {
        max(min(first, second), min(max(first, second), third))
    }

    /// 在游戏这类不透明窗口中，两条中线足以区分不透明画面和透明填充。
    private static func gameRegion(in bytes: UnsafePointer<UInt8>, bytesPerRow: Int)
        -> (columns: ClosedRange<Int>, rows: ClosedRange<Int>)? {
        let middleRow = bytes.advanced(by: (height / 2) * bytesPerRow)
        let columns = 0..<width
        guard let left = columns.first(where: { middleRow[$0 * 4 + 3] >= 128 }),
              let right = columns.last(where: { middleRow[$0 * 4 + 3] >= 128 }),
              right - left >= width / 2 else { return nil }

        let middleColumn = bytes.advanced(by: ((left + right) / 2) * 4 + 3)
        let rows = 0..<height
        guard let top = rows.first(where: { middleColumn[$0 * bytesPerRow] >= 128 }),
              let bottom = rows.last(where: { middleColumn[$0 * bytesPerRow] >= 128 }),
              bottom - top >= height / 2 else { return nil }

        let contentWidth = Double(right - left + 1)
        let contentHeight = Double(bottom - top + 1)
        guard abs(contentWidth - contentHeight * Double(width) / Double(height)) <= 8 else { return nil }
        return (left...right, top...bottom)
    }
}
