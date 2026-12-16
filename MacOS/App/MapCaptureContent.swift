import CoreGraphics
import Foundation

/// 识别 ScreenCaptureKit 单窗口捕获中的透明留边和内容实际范围。
enum MapCaptureContent {
    struct RouteWindowReadiness {
        private var previousID: CGWindowID?
        private var previousSize: CGSize?
        private var previousPixels: CGSize?

        mutating func observe(id: CGWindowID, size: CGSize?, pixels: CGSize) -> Bool {
            guard let size, size.width >= 320, size.height >= 180,
                  pixels.width >= 320, pixels.height >= 180,
                  abs((size.width / size.height) / (pixels.width / pixels.height) - 1) < 0.03 else {
                self = .init()
                return false
            }
            let stable = previousID == id && previousSize == size && previousPixels == pixels
            previousID = id
            previousSize = size
            previousPixels = pixels
            return stable
        }
    }

    /// 窗口平移不改变独立窗口的识别画面，只影响发送到屏幕绝对位置的事件。
    static func matchesWindow(_ captured: CGRect, _ current: CGRect, forScreenPosition: Bool) -> Bool {
        forScreenPosition ? captured == current : captured.size == current.size
    }

    /// 完整窗口捕获可能在缓冲区内缩放并留边，实际窗口仍对应其中的游戏画面。
    static func cropWindowSurface(_ image: CGImage, reportedContent: CGRect?, windowSize: CGSize? = nil)
        -> (image: CGImage, rectangle: CGRect) {
        let full = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let windowAspect = windowSize.map { $0.width / $0.height } ?? full.width / full.height
        let relativeAspect = windowAspect / (full.width / full.height)
        let transparent = crop(image)
        if transparent.image !== image, isWindowSized(transparent.rectangle, relativeAspect: relativeAspect) {
            return transparent
        }
        if let pixels = reportedContent?.intersection(full), !pixels.isEmpty, pixels != full {
            let relative = normalized(pixels, in: full)
            // 台前调度等场景有时只报告可见片段。留下完整窗口的 HUD 供识别。
            if isWindowSized(relative, relativeAspect: relativeAspect), let cropped = image.cropping(to: pixels) {
                return (cropped, relative)
            }
        }
        return (image, CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    private static func isWindowSized(_ bounds: CGRect, relativeAspect: CGFloat) -> Bool {
        bounds.width > 0.5 && bounds.height > 0.5 && abs(bounds.width / bounds.height / relativeAspect - 1) < 0.02
    }

    private static func normalized(_ pixels: CGRect, in full: CGRect) -> CGRect {
        CGRect(x: pixels.minX / full.width, y: pixels.minY / full.height,
               width: pixels.width / full.width, height: pixels.height / full.height)
    }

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
        return (cropped, normalized(pixels, in: CGRect(x: 0, y: 0, width: image.width, height: image.height)))
    }
}
