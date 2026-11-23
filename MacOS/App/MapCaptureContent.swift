import CoreGraphics
import Foundation

/// 识别 ScreenCaptureKit 单窗口捕获中的透明留边和内容实际范围。
enum MapCaptureContent {
    static func crop(_ image: CGImage) -> (image: CGImage, rectangle: CGRect) {
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        if [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) { return (image, whole) }
        let width = 320
        let height = max(1, image.height * width / image.width)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let bounds: CGRect? = bytes.withUnsafeMutableBytes { buffer in
            guard let rgba = buffer.bindMemory(to: UInt8.self).baseAddress,
                  let context = CGContext(data: rgba, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return nil }
            context.setBlendMode(.copy)
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            let columns = 0..<width
            let rows = 0..<height
            let middleOffset = (height / 2) * width * 4
            guard let left = columns.first(where: { rgba[middleOffset + $0 * 4 + 3] >= 128 }),
                  let right = columns.last(where: { rgba[middleOffset + $0 * 4 + 3] >= 128 }),
                  let top = rows.first(where: { rgba[$0 * width * 4 + (left + right) / 2 * 4 + 3] >= 128 }),
                  let bottom = rows.last(where: { rgba[$0 * width * 4 + (left + right) / 2 * 4 + 3] >= 128 }),
                  right - left > width / 2, bottom - top > height / 2 else { return nil }
            return CGRect(x: Double(left) / Double(width), y: Double(top) / Double(height),
                          width: Double(right - left + 1) / Double(width), height: Double(bottom - top + 1) / Double(height))
        }
        guard let bounds, bounds != whole else { return (image, whole) }
        let pixels = CGRect(x: bounds.minX * Double(image.width), y: bounds.minY * Double(image.height),
                            width: bounds.width * Double(image.width), height: bounds.height * Double(image.height)).integral
        guard let cropped = image.cropping(to: pixels) else { return (image, whole) }
        return (cropped, bounds)
    }
}
