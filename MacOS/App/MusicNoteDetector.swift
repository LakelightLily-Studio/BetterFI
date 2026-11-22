import CoreVideo
import Foundation

/// 按 macOS 16:10 实测判定点取色，沿用原版的蓝色阈值和最短按住时间。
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
    private static let minimumHold = Duration.milliseconds(80)

    private var pressedAt = [Duration?](repeating: nil, count: lanePositions.count)
    /// 每条轨道各自见过一次空闲亮点，允许已经开始下落的乐曲完成就绪检查。
    private var idleSeen = [Bool](repeating: false, count: lanePositions.count)
    private(set) var isArmed = false

    /// 返回还未识别到空闲判定点的轨道，用于报告就绪超时。
    var missingIdleLanes: [Int] { idleSeen.indices.filter { !idleSeen[$0] } }

    /// 每条轨道至少出现一次空闲亮点后再开始；六条轨道无需在同一帧都空闲。
    mutating func update(blue: [UInt8], at time: Duration) -> [Transition] {
        guard blue.count == Self.lanePositions.count else { return [] }
        guard isArmed else {
            for index in blue.indices where blue[index] >= Self.idleBlue {
                idleSeen[index] = true
            }
            isArmed = idleSeen.allSatisfy { $0 }
            return []
        }

        var transitions: [Transition] = []
        for index in blue.indices {
            if let start = pressedAt[index] {
                if blue[index] >= Self.idleBlue && time - start >= Self.minimumHold {
                    pressedAt[index] = nil
                    transitions.append(.release(index))
                }
            } else if blue[index] < Self.idleBlue {
                pressedAt[index] = time
                transitions.append(.press(index))
            }
        }
        return transitions
    }

    /// BGRA 的首字节是蓝色。只读六个像素，不复制游戏帧，也不假定每行紧密排列。
    static func sample(_ buffer: CVPixelBuffer) -> [UInt8]? {
        guard CVPixelBufferGetWidth(buffer) == width, CVPixelBufferGetHeight(buffer) == height,
              CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        return lanePositions.map { bytes[$0.row * bytesPerRow + $0.column * 4] }
    }
}
