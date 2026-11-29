import Accelerate
import CoreGraphics
import CoreVideo

/// 保留 ScreenCaptureKit 帧的只读像素及其有效内容边界。
struct PickFramePixels: @unchecked Sendable {
    let buffer: CVPixelBuffer
    let content: CGRect

    /// 直接将 BGRA 区域转换为模板匹配所需的灰度，避免往返 Core Graphics。
    func copyGray(to destination: UnsafeMutableRawPointer, width: Int, height: Int,
                  left: Int, top: Int, contentWidth: Int, contentHeight: Int) -> Bool? {
        let bounds = CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        guard bounds.contains(content), content == content.integral,
              content.width == CGFloat(contentWidth), content.height == CGFloat(contentHeight),
              left >= 0, top >= 0, left + width <= contentWidth, top + height <= contentHeight,
              CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }

        let stride = CVPixelBufferGetBytesPerRow(buffer)
        let pixels = base.advanced(by: Int(content.minY) * stride + Int(content.minX) * 4)
        var source = vImage_Buffer(data: pixels.advanced(by: top * stride + left * 4),
                                   height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: stride)
        var target = vImage_Buffer(data: destination, height: vImagePixelCount(height),
                                   width: vImagePixelCount(width), rowBytes: width)
        let bgraWeights: [Int16] = [29, 150, 77, 0]
        guard vImageMatrixMultiply_ARGB8888ToPlanar8(&source, &target, bgraWeights,
                                                     256, nil, 0, vImage_Flags(kvImageDoNotTile)) == kvImageNoError else {
            return nil
        }

        let scale = Double(contentHeight) / 1080
        let scrollX = Int((Double(contentWidth) / 2 + 102 * scale).rounded())
        let scrollTop = Int((524 * scale).rounded())
        let scrollHeight = Int((30 * scale).rounded()) + 1
        return Self.hasScrollColors(height: scrollHeight) { row in
            let offset = (scrollTop + row) * stride + scrollX * 4
            return (pixels.load(fromByteOffset: offset, as: UInt8.self),
                    pixels.load(fromByteOffset: offset + 1, as: UInt8.self),
                    pixels.load(fromByteOffset: offset + 2, as: UInt8.self))
        }
    }

    /// 滚动图标的黄色标记需位于两个白色端点之间。
    static func hasScrollColors(height: Int, components: (Int) -> (UInt8, UInt8, UInt8)) -> Bool {
        var whiteSeen = false
        var yellowAfterWhite = false
        for row in 0..<height {
            let (blue, green, red) = components(row)
            if min(blue, green, red) >= 230 {
                if yellowAfterWhite { return true }
                whiteSeen = true
            } else if whiteSeen, red >= 225, green >= 195, blue <= 100 {
                yellowAfterWhite = true
            }
        }
        return false
    }
}
