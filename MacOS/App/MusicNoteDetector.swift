import CoreVideo
import Foundation

/// 按 Windows 截图管线的六个判定点、蓝色阈值和最短按住时间识别音符。
struct MusicNoteDetector {
    /// 积累的按键状态以轨道索引区分，支持同一帧触发多键。
    enum Transition: Equatable {
        case press(Int)
        case release(Int)
    }

    static let width = 1920
    static let height = 1080
    static let lanePositions = [417, 628, 844, 1061, 1277, 1493]
    static let judgeY = 921
    private static let idleBlue: UInt8 = 220
    private static let minimumHold = Duration.milliseconds(80)

    private var pressedAt = [Duration?](repeating: nil, count: lanePositions.count)
    private(set) var isArmed = false

    /// 等到六条轨道都处于空闲亮色再开始；避免一启动就把暗色过场当成长按音符。
    mutating func update(blue: [UInt8], at time: Duration) -> [Transition] {
        guard blue.count == Self.lanePositions.count else { return [] }
        guard isArmed else {
            isArmed = blue.allSatisfy { $0 >= Self.idleBlue }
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
        let row = base.advanced(by: judgeY * CVPixelBufferGetBytesPerRow(buffer)).assumingMemoryBound(to: UInt8.self)
        return lanePositions.map { row[$0 * 4] }
    }
}
