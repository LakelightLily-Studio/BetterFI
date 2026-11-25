import CoreVideo
import Foundation

/// 按 macOS 16:10 实测判定点取色，用空闲亮度和两道阈值区分音符与波动。
struct MusicNoteDetector {
    /// 同一轨道在判定线上方、线上和下方的蓝色亮度。
    struct Sample: Sendable {
        let leading: UInt8
        let center: UInt8
        let trailing: UInt8
    }

    /// 积累的按键状态以轨道索引区分，支持同一帧触发多键。
    enum Transition: Equatable {
        case press(Int)
        case release(Int)
    }

    static let width = 1920
    static let height = 1200

    /// A、S、D、J、K、L 在 1920×1200 捕获帧上的实测坐标，原点在左上角。
    private static let lanePositions: [(column: Int, row: Int)] = [
        (325, 1027), (582, 1027), (836, 1030), (1088, 1030), (1339, 1028), (1591, 1030)
    ]
    private static let idleBlue: UInt8 = 220
    private static let minimumHold = Duration.milliseconds(36)
    private static let sustainedAfter = Duration.milliseconds(50)
    private static let bandOffset = 12.0

    /// 每条轨道独立校准亮度，并记住音符跨越判定线的顺序。
    private struct Lane {
        var idle = Sample(leading: 0, center: 0, trailing: 0)
        var leadingAt: Duration?
        var wasTrailing = false
        var pressedAt: Duration?
        var sustained = false
        var sawClearFrame = false

        var ready: Bool { idle.center >= MusicNoteDetector.idleBlue }

        mutating func update(_ sample: Sample, at time: Duration, displayedAt: Duration, index: Int) -> Transition? {
            guard ready else {
                idle = Sample(leading: max(idle.leading, sample.leading), center: max(idle.center, sample.center),
                              trailing: max(idle.trailing, sample.trailing))
                return nil
            }

            let leading = Self.isCovered(sample.leading, idle: idle.leading)
            let trailing = Self.isCovered(sample.trailing, idle: idle.trailing)
            let crossed = trailing && !wasTrailing && leadingAt.map {
                displayedAt > $0 && displayedAt - $0 <= .milliseconds(45)
            } == true
            leadingAt = leading ? displayedAt : nil
            wasTrailing = trailing
            let pressBelow = min(MusicNoteDetector.idleBlue, idle.center - 7)
            let releaseAt = min(MusicNoteDetector.idleBlue + 3, idle.center - 2)
            let centerCovered = sample.center < pressBelow

            if let pressedAt {
                if sample.center < releaseAt {
                    if centerCovered, (leading && trailing) || time - pressedAt >= MusicNoteDetector.sustainedAfter {
                        sustained = true
                    }
                    sawClearFrame = false
                    return nil
                }
                let confirmed = !sustained || sawClearFrame
                sawClearFrame = true
                guard confirmed, time - pressedAt >= MusicNoteDetector.minimumHold else { return nil }
                self.pressedAt = nil
                return .release(index)
            }

            if centerCovered || crossed {
                pressedAt = time
                sustained = leading && trailing
                sawClearFrame = false
                return .press(index)
            }
            if sample.center >= releaseAt, !leading, !trailing {
                idle = Sample(leading: max(idle.leading, sample.leading), center: idle.center,
                              trailing: max(idle.trailing, sample.trailing))
            }
            return nil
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
        guard samples.count == lanes.count else { return [] }
        var transitions: [Transition] = []
        for index in samples.indices {
            if let transition = lanes[index].update(samples[index], at: time, displayedAt: displayedAt ?? time, index: index) {
                transitions.append(transition)
            }
        }
        return transitions
    }

    /// 一次锁定帧缓冲就读取判定线及相邻两条采样带。
    static func sample(_ buffer: CVPixelBuffer) -> [Sample]? {
        guard CVPixelBufferGetWidth(buffer) == width, CVPixelBufferGetHeight(buffer) == height,
              CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        guard let region = gameRegion(in: bytes, bytesPerRow: bytesPerRow) else { return nil }
        let scaleX = Double(region.columns.count) / Double(width)
        let scaleY = Double(region.rows.count) / Double(height)
        let bandDelta = Int((bandOffset * scaleY).rounded()) * bytesPerRow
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
            return Sample(leading: median(center[-bandDelta - 4], center[-bandDelta], center[-bandDelta + 4]),
                          center: line,
                          trailing: median(center[bandDelta - 4], center[bandDelta], center[bandDelta + 4]))
        }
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
