import CoreVideo
import Foundation

/// 按 macOS 16:10 实测判定点取色，用空闲亮度和两道阈值区分音符与波动。
struct MusicNoteDetector {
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

    private var pressedAt = [Duration?](repeating: nil, count: lanePositions.count)
    /// 各轨独立校准，因此不要求六键同时亮起。
    private var idleLevel = [UInt8](repeating: 0, count: lanePositions.count)
    private(set) var isArmed = false

    /// 返回还未识别到空闲判定点的轨道，用于报告就绪超时。
    var missingIdleLanes: [Int] { idleLevel.indices.filter { idleLevel[$0] < Self.idleBlue } }

    /// 每条轨道至少出现一次空闲亮点后再开始；六条轨道无需在同一帧都空闲。
    mutating func update(blue: [UInt8], at time: Duration) -> [Transition] {
        guard blue.count == Self.lanePositions.count else { return [] }
        guard isArmed else {
            for index in blue.indices {
                idleLevel[index] = max(idleLevel[index], blue[index])
            }
            isArmed = missingIdleLanes.isEmpty
            return []
        }

        var transitions: [Transition] = []
        for index in blue.indices {
            let pressBelow = min(Self.idleBlue, idleLevel[index] - 7)
            let releaseAt = min(Self.idleBlue + 3, idleLevel[index] - 2)
            if let start = pressedAt[index] {
                if blue[index] >= releaseAt && time - start >= Self.minimumHold {
                    pressedAt[index] = nil
                    transitions.append(.release(index))
                }
            } else if blue[index] < pressBelow {
                pressedAt[index] = time
                transitions.append(.press(index))
            }
        }
        return transitions
    }

    /// 排除透明留边后，对每个判定点使用五个像素的中位数过滤单点异常。
    static func sample(_ buffer: CVPixelBuffer) -> [UInt8]? {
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
        return lanePositions.map { point in
            let column = region.columns.lowerBound + Int((Double(point.column) * scaleX).rounded())
            let row = region.rows.lowerBound + Int((Double(point.row) * scaleY).rounded())
            let center = bytes.advanced(by: row * bytesPerRow + column * 4)
            let left = center[-4]
            let right = center[4]
            let above = center[-bytesPerRow]
            let below = center[bytesPerRow]
            let middleLow = max(min(left, right), min(above, below))
            let middleHigh = min(max(left, right), max(above, below))
            return max(min(middleLow, middleHigh), min(center[0], max(middleLow, middleHigh)))
        }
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
