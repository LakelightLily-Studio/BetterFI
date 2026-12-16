import CoreGraphics
import Foundation
import ImageIO

/// 检测红血和营养袋图标，在用户设置的间隔内最多发送一次道具键。
@MainActor
final class AutoEatTrigger {
    private struct Templates {
        let recovery: CGImage
        let resurrection: CGImage
    }

    private let templates: Templates?
    private var previousCheck: ContinuousClock.Instant?
    private var lastEat: ContinuousClock.Instant?
    private var lastResurrection: ContinuousClock.Instant?

    init(resources: URL? = Bundle.main.resourceURL) {
        let directory = resources?.appending(path: "AutoEat")
        if let directory,
           let recovery = Self.loadImage(directory.appending(path: "Recovery.png")),
           let resurrection = Self.loadImage(directory.appending(path: "Resurrection.png")) {
            templates = Templates(recovery: recovery, resurrection: resurrection)
        } else {
            templates = nil
        }
    }

    func reset() {
        previousCheck = nil
        lastEat = nil
        lastResurrection = nil
    }

    /// 两种图标共用道具键，复活优先且使用独立的两秒间隔。
    func process(_ image: CGImage, displayedAt: ContinuousClock.Instant, maxAge: Duration,
                 checkInterval: Duration, eatInterval: Duration, isCurrent: () -> Bool,
                 press: () async throws -> Bool) async throws {
        try await processFood(image, displayedAt: displayedAt, maxAge: maxAge, checkInterval: checkInterval,
                              eatInterval: eatInterval, canRecover: nil, canRevive: true, isCurrent: isCurrent) { _ in
            try await press()
        }
    }

    func processFood(_ image: CGImage, displayedAt: ContinuousClock.Instant, maxAge: Duration,
                     checkInterval: Duration, eatInterval: Duration, canRecover: Bool?, canRevive: Bool,
                     isCurrent: () -> Bool, press: (Bool) async throws -> Bool) async throws {
        try Task.checkCancellation()
        let now = ContinuousClock.now
        guard let templates, now - displayedAt <= maxAge,
              previousCheck.map({ now - $0 >= checkInterval }) ?? true, isCurrent() else { return }
        previousCheck = now

        let scale = min(Double(image.width) / 1920, Double(image.height) / 1080)
        let reviveDue = canRevive && (lastResurrection.map { now - $0 >= .seconds(2) } ?? true)
        let canEat = lastEat.map { now - $0 >= eatInterval } ?? true
        let revive = reviveDue && Self.matches(templates.resurrection, in: image, scale: scale, roiSize: (18, 19))
        let eat = !revive && canEat && (canRecover ?? Self.isLowHealth(image, scale: scale))
            && Self.matches(templates.recovery, in: image, scale: scale, roiSize: (23, 23))
        guard revive || eat, isCurrent(), ContinuousClock.now - displayedAt <= maxAge else { return }

        guard try await press(revive) else { return }
        if revive { lastResurrection = .now }
        else { lastEat = .now }
    }

    private static func loadImage(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// 原版在 1080p 画面左上角坐标系的 (808, 1010) 读取红血像素。
    private static func isLowHealth(_ image: CGImage, scale: Double) -> Bool {
        let x = Int(808 * scale)
        let y = Int(1010 * scale)
        guard let crop = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return false }
        var pixel = [UInt8](repeating: 0, count: 4)
        let read = pixel.withUnsafeMutableBytes { buffer -> Bool in
            let format = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            guard let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                          bytesPerRow: 4, space: colorSpace, bitmapInfo: format) else { return false }
            context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        return read && pixel[0] == 255 && pixel[1] == 90 && pixel[2] == 90
    }

    /// 只转换图标附近的小块画面，模板与搜索范围按同一比例缩放。
    private static func matches(_ template: CGImage, in image: CGImage, scale: Double,
                                roiSize: (width: Double, height: Double)) -> Bool {
        let region = CGRect(x: 1810 * scale, y: 778 * scale,
                            width: roiSize.width * scale, height: roiSize.height * scale).integral
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let width = Int((Double(template.width) * scale).rounded())
        let height = Int((Double(template.height) * scale).rounded())
        let sourceWidth = Int(region.width)
        let sourceHeight = Int(region.height)
        guard width > 0, height > 0, width <= sourceWidth, height <= sourceHeight,
              bounds.contains(region), let sample = image.cropping(to: region),
              let source = grayscale(sample, width: sourceWidth, height: sourceHeight),
              let pattern = grayscale(template, width: width, height: height) else { return false }

        let count = Double(pattern.count)
        let patternMean = pattern.reduce(0.0) { $0 + Double($1) } / count
        let centered = pattern.map { Double($0) - patternMean }
        let patternEnergy = centered.reduce(0.0) { $0 + $1 * $1 }
        guard patternEnergy > 0 else { return false }

        for originY in 0...(sourceHeight - height) {
            for originX in 0...(sourceWidth - width) {
                var sum = 0.0
                var squares = 0.0
                var correlation = 0.0
                for y in 0..<height {
                    let row = (originY + y) * sourceWidth + originX
                    for x in 0..<width {
                        let pixel = Double(source[row + x])
                        sum += pixel
                        squares += pixel * pixel
                        correlation += pixel * centered[y * width + x]
                    }
                }
                let energy = squares - sum * sum / count
                if energy > 0, correlation >= 0.8 * (energy * patternEnergy).squareRoot() { return true }
            }
        }
        return false
    }

    private static func grayscale(_ image: CGImage, width: Int, height: Int) -> [UInt8]? {
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? pixels : nil
    }
}
