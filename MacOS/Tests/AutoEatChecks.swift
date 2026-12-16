import CoreGraphics
import Foundation
import ImageIO

/// 用包内原版模板合成画面，并记录触发器请求的按键次数。
enum AutoEatChecks {
    @MainActor static func run(resources: URL) async throws {
        func load(_ name: String) -> CGImage {
            let url = resources.appending(path: "AutoEat/\(name).png")
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                fatalError("缺少自动吃药模板 \(name)")
            }
            return image
        }
        let recovery = load("Recovery")
        let resurrection = load("Resurrection")
        let trigger = AutoEatTrigger(resources: resources)
        var presses = 0

        func process(_ image: CGImage, focused: Bool = true, age: Duration = .zero,
                     checkInterval: Duration = .zero, eatInterval: Duration = .seconds(1)) async throws {
            try await trigger.process(image, displayedAt: .now - age, maxAge: .milliseconds(150),
                                      checkInterval: checkInterval, eatInterval: eatInterval, isCurrent: { focused }) {
                presses += 1
                return true
            }
        }

        let red = frame(width: 1920, lowHealth: true)
        let ready = frame(width: 1920, lowHealth: true, icon: recovery)
        let revive = frame(width: 1920, lowHealth: false, icon: resurrection)
        try await process(frame(width: 1920, lowHealth: false, icon: recovery))
        try await process(red)
        try await process(ready, focused: false)
        try await process(ready, age: .seconds(1))
        precondition(presses == 0, "血量正常、缺少恢复图标、失焦或帧过期时触发了吃药")
        try await process(ready, checkInterval: .seconds(1))
        precondition(presses == 0, "检查间隔未生效")
        try await process(ready)
        try await process(ready)
        try await process(red, eatInterval: .zero)
        precondition(presses == 1, "红血、吃药间隔或营养袋移除后的行为异常")
        try await process(revive)
        try await process(revive)
        precondition(presses == 2, "复活识别或独立复活间隔异常")

        trigger.reset()
        var native: [Bool] = []
        func observe(_ image: CGImage, low: Bool, down: Bool) async throws {
            try await trigger.processFood(image, displayedAt: .now, maxAge: .milliseconds(150), checkInterval: .zero,
                                          eatInterval: .seconds(1), canRecover: low, canRevive: down, isCurrent: { true }) { revive in
                native.append(revive)
                return true
            }
        }
        try await observe(ready, low: false, down: false)
        try await observe(revive, low: true, down: false)
        try await observe(red, low: true, down: true)
        precondition(native.isEmpty)
        try await observe(frame(width: 1920, lowHealth: false, icon: recovery), low: true, down: false)
        try await observe(ready, low: true, down: false)
        try await observe(revive, low: false, down: true)
        try await observe(revive, low: false, down: true)
        precondition(native == [false, true])

        for width in [1280, 2560] {
            trigger.reset()
            let previousPresses = presses
            try await process(frame(width: width, lowHealth: true, icon: recovery))
            try await process(frame(width: width, lowHealth: false, icon: resurrection))
            precondition(presses == previousPresses + 2, "\(width) 像素宽的画面未正确缩放模板和坐标")
        }
        print("自动吃药红血、图标缩放、间隔、帧龄和失焦检查通过")
    }

    private static func frame(width: Int, lowHealth: Bool, icon: CGImage? = nil) -> CGImage {
        let height = width * 9 / 16
        let scale = Double(width) / 1920
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: 0, space: colorSpace,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if lowHealth {
            context.setFillColor(CGColor(srgbRed: 1, green: 90.0 / 255, blue: 90.0 / 255, alpha: 1))
            context.fill(CGRect(x: Int(808 * scale), y: height - 1 - Int(1010 * scale), width: 1, height: 1))
        }
        if let icon {
            let iconWidth = Int((Double(icon.width) * scale).rounded())
            let iconHeight = Int((Double(icon.height) * scale).rounded())
            context.interpolationQuality = .medium
            context.draw(icon, in: CGRect(x: Int(1810 * scale), y: height - Int(778 * scale) - iconHeight,
                                          width: iconWidth, height: iconHeight))
        }
        return context.makeImage()!
    }
}
