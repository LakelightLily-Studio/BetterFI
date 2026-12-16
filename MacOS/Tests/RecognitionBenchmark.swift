import AppKit
import CoreGraphics
import CoreText
import CoreVideo
import Foundation
import ImageIO

@main
/// 使用合成游戏帧检查管道识别的正确性、取消行为和稳态耗时。
struct RecognitionBenchmark {
    @MainActor static func main() async throws {
        checkCaptureActivity()
        checkMusicNotes()
        checkMusicPlayMarker()
        try await checkAlbumTitleBounds()
        try await checkAlbumPlayEntry()
        try await checkAlbumDifficultyAndStart()
        var presses = 0
        let ready = PickPrompt(detected: true, score: 1, x: 0, y: 0, textX: 0, textY: 0, textWidth: 1, textHeight: 1,
                               isTransitioning: false, isExcludedIcon: false, isLKeyPresent: false, requiresScroll: false,
                               text: "", confidence: 0)
        let noNameStart = ContinuousClock.now
        var fadingName = ready
        fadingName.nameHasVisibleText = false
        var visibleName = ready
        visibleName.nameHasVisibleText = true
        var nameFallback = PickFrameRunner.NameFallback()
        guard !nameFallback.shouldRecognize(fadingName, at: noNameStart),
              !nameFallback.shouldRecognize(fadingName, at: noNameStart + .milliseconds(49)),
              nameFallback.shouldRecognize(fadingName, at: noNameStart + .milliseconds(50)),
              !nameFallback.shouldRecognize(fadingName, at: noNameStart + .milliseconds(129)),
              nameFallback.shouldRecognize(fadingName, at: noNameStart + .milliseconds(130)) else {
            fatalError("空名称引导帧未让给后续画面，或持续出现的提示失去后备识别")
        }
        nameFallback = .init()
        guard !nameFallback.shouldRecognize(fadingName, at: noNameStart),
              nameFallback.shouldRecognize(visibleName, at: noNameStart + .milliseconds(8)) else {
            fatalError("名称在下一帧出现后应立即允许后备识别")
        }
        guard !nameFallback.shouldWaitForCurrentResult(visibleName, at: noNameStart + .milliseconds(149)),
              nameFallback.shouldWaitForCurrentResult(visibleName, at: noNameStart + .milliseconds(150)) else {
            fatalError("持续未命中的名称未在预定时刻恢复当前帧识别")
        }
        print("空名称淡入复查、可见名称立即回退及后备识别节流检查通过")
        let sent = try await PickFrameRunner.run(prompt: ready, isForeground: { true }) {
            presses += 1
        }
        guard sent, presses == 1 else { fatalError("一帧没有恰好发送一次交互") }
        presses = 0
        let lostFocus = try await PickFrameRunner.run(prompt: ready, isForeground: { false }) {
            presses += 1
        }
        guard !lostFocus, presses == 0 else { fatalError("失焦后继续交互") }
        for prompt in [PickPrompt(detected: false, score: 0, x: 0, y: 0, textX: 0, textY: 0, textWidth: 1, textHeight: 1,
                                 isTransitioning: false, isExcludedIcon: false, isLKeyPresent: false, requiresScroll: false,
                                 text: "", confidence: 0),
                       PickPrompt(detected: true, score: 1, x: 0, y: 0, textX: 0, textY: 0, textWidth: 1, textHeight: 1,
                                  isTransitioning: true, isExcludedIcon: false, isLKeyPresent: false, requiresScroll: false,
                                  text: "", confidence: 0)] {
            _ = try await PickFrameRunner.run(prompt: prompt, isForeground: { true }) {
                presses += 1
            }
        }
        guard presses == 0 else { fatalError("未命中或动画帧发生交互") }
        let cancelledFrame = Task { @MainActor in
            try await PickFrameRunner.run(prompt: ready, isForeground: { true }) {
                presses += 1
            }
        }
        cancelledFrame.cancel()
        do { _ = try await cancelledFrame.value; fatalError("取消后继续交互") }
        catch is CancellationError {
            guard presses == 0 else { fatalError("已取消的帧发送了按键") }
            print("单帧一次交互、失焦、未命中、动画跳过与取消检查通过")
        }

        let resources = URL(fileURLWithPath: CommandLine.arguments[1])
        try await AutoEatChecks.run(resources: resources)
        let rules = try PickNameRules(resources: resources)
        for mode in [PickNameFilter.Mode.blacklist, .whitelist] {
            let native = PickNameFilter(enabled: false, mode: mode, rules: rules, ignoredKeywords: "矿石",
                                        excludedNames: "甜甜花", fuzzyExcludedNames: "蘑菇", allowedNames: "铁 块")
            guard native.decideNative("铁块").shouldPick, !native.decideNative("甜甜花").shouldPick,
                  !native.decideNative("我在此处的声望").shouldPick, !native.decideNative(" ").shouldPick,
                  !native.decideNative("虚构的蘑菇矿石").shouldPick else {
                fatalError("Faritone 原生名称判断与所选名单不符")
            }
        }
        guard !PickNameFilter(enabled: false, rules: nil).decideNative("铁块").shouldPick else {
            fatalError("内置名单缺失时不应执行 Faritone 拾取")
        }
        let filter = PickNameFilter(enabled: true, rules: rules, ignoredKeywords: "矿石, 蘑菇")
        guard filter.decide("日落果").shouldPick else { fatalError("普通物品被名称过滤拦截") }
        guard !filter.decide("铁矿石").shouldPick else { fatalError("忽略关键词未生效") }
        guard !filter.decide("长时间").shouldPick else { fatalError("内置排除词未生效") }
        guard filter.decide("盐").shouldPick, !filter.decide("石").shouldPick else { fatalError("单字物品过滤异常") }
        guard !filter.decide("| 烹饪 .").shouldPick, !filter.decide("进入[靶场").shouldPick,
              filter.decide("烹饪食材").shouldPick else { fatalError("默认黑名单或 OCR 清理判断异常") }
        let blacklistOverrides = PickNameFilter(enabled: true, rules: rules, ignoredKeywords: "烹饪", excludedNames: "薄荷",
                                                allowedNames: "烹饪；长时间")
        guard blacklistOverrides.decide("烹饪", isExcludedIcon: true).shouldPick,
              !blacklistOverrides.decide("薄荷").shouldPick, !blacklistOverrides.decide("长时间").shouldPick else {
            fatalError("黑名单的允许项、排除项优先级异常")
        }
        let flowerFilter = PickNameFilter(enabled: true, rules: rules, ignoredKeywords: "风车菊")
        guard !flowerFilter.decide("风车菊").shouldPick, !flowerFilter.decide("车菊").shouldPick,
              flowerFilter.decide("甜甜花").shouldPick, flowerFilter.decide("小车菊").shouldPick else {
            fatalError("漏读首字过滤范围不正确")
        }
        let fuzzyBlacklist = PickNameFilter(enabled: true, rules: rules, fuzzyExcludedNames: "矿石, 蘑菇")
        guard !fuzzyBlacklist.decide("铁矿石").shouldPick, !fuzzyBlacklist.decide("蘑菇").shouldPick,
              fuzzyBlacklist.decide("日落果").shouldPick else { fatalError("模糊不拾取规则异常") }
        let whitelist = PickNameFilter(enabled: true, mode: .whitelist, rules: rules, allowedNames: "测试物品")
        let excludeName = PickNameFilter(enabled: true, mode: .whitelist, rules: rules, excludedNames: "金蕨")
        let excludeOCR = PickNameFilter(enabled: true, mode: .whitelist, rules: rules, excludedNames: "金厥")
        guard whitelist.decide("薄荷").shouldPick, whitelist.decide("测试物品").shouldPick,
              !whitelist.decide("烹饪").shouldPick, !whitelist.decide("薄荷", isExcludedIcon: true).shouldPick,
              whitelist.decide("金厥").reason.contains("金蕨"), !whitelist.decide("金小厥").shouldPick,
              !excludeName.decide("金蕨").shouldPick, !excludeName.decide("金厥").shouldPick, !excludeOCR.decide("金厥").shouldPick else {
            fatalError("白名单的精确匹配、模糊匹配或排除优先级异常")
        }
        guard !PickNameFilter(enabled: true, rules: nil).decide("薄荷").shouldPick,
              PickNameFilter(enabled: false, rules: nil).decide(nil).shouldPick else { fatalError("名单不可用时的判断异常") }
        print("原版黑白名单、单字模糊规则与自定义过滤检查通过")

        let textWidth = 1920
        let textHeight = 1080
        let context = CGContext(data: nil, width: textWidth, height: textHeight, bitsPerComponent: 8,
                                bytesPerRow: textWidth * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(NSColor.black.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: textWidth, height: textHeight))
        let font = CTFontCreateWithName("PingFang SC" as CFString, 34, nil)
        let attributed = NSAttributedString(string: "薄荷", attributes: [
            .font: font,
            .foregroundColor: NSColor.white
        ])
        context.textPosition = CGPoint(x: 1210, y: 640)
        CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
        let ocrPrompt = PickPrompt(detected: true, score: 1, x: 1100, y: 400,
                                   textX: 1205, textY: 400, textWidth: 453, textHeight: 51,
                                   isTransitioning: false, isExcludedIcon: false,
                                   isLKeyPresent: false, requiresScroll: false, text: "", confidence: 0)
        let itemNameRecognizer = ItemNameRecognizer()
        await itemNameRecognizer.warmUp()
        let ocrImage = context.makeImage()!
        let ocrStart = ContinuousClock.now
        let ocrResult = try await itemNameRecognizer.recognize(in: ocrImage, prompt: ocrPrompt)
        let ocrElapsed = ContinuousClock.now - ocrStart
        guard ocrResult.text.contains("薄荷") else { fatalError("中文物品名称 OCR 未命中: \(ocrResult.text)") }
        let cachedStart = ContinuousClock.now
        let cachedResult = try await itemNameRecognizer.recognize(in: ocrImage, prompt: ocrPrompt)
        let cachedElapsed = ContinuousClock.now - cachedStart
        guard cachedResult.text == ocrResult.text else { fatalError("相同画面 OCR 缓存结果不一致") }
        let changedContext = CGContext(data: nil, width: 1920, height: 1080, bitsPerComponent: 8,
                                       bytesPerRow: 1920 * 4, space: CGColorSpaceCreateDeviceRGB(),
                                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        changedContext.setFillColor(NSColor.black.cgColor)
        changedContext.fill(CGRect(x: 0, y: 0, width: 1920, height: 1080))
        changedContext.textPosition = CGPoint(x: 1210, y: 640)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "风车菊", attributes: [
            .font: font,
            .foregroundColor: NSColor.white
        ])), changedContext)
        guard let originalSample = ItemNameRecognizer.prepare(in: ocrImage, prompt: ocrPrompt),
              let repeatedSample = ItemNameRecognizer.prepare(in: ocrImage, prompt: ocrPrompt),
              let changedSample = ItemNameRecognizer.prepare(in: changedContext.makeImage()!, prompt: ocrPrompt),
              originalSample.key == repeatedSample.key, originalSample.key != changedSample.key else {
            fatalError("后台结果的像素核验未区分变更后的名称")
        }
        let changedResult = try await itemNameRecognizer.recognize(changedSample)
        guard changedResult.text == "风车菊" else { fatalError("名称区域变化后未重新识别：\(changedResult.text)") }
        func milliseconds(_ duration: Duration) -> Double {
            Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
        }
        print("中文物品名称 OCR 检查通过，首次 \(milliseconds(ocrElapsed)) ms，同画面缓存 \(milliseconds(cachedElapsed)) ms")

        // 走打包后的进程协议，确认原版模型在独立测试里实际返回中文。
        let nameRegion = CGRect(x: ocrPrompt.textX, y: ocrPrompt.textY,
                                width: ocrPrompt.textWidth, height: ocrPrompt.textHeight)
        guard let lineImage = ocrImage.cropping(to: nameRegion) else {
            fatalError("无法裁剪单行 OCR 测试文字")
        }
        let paddle = PickPromptRecognizer(resources: resources)
        let paddleDeadline = ContinuousClock.now + .seconds(3)
        var paddleResult = try await paddle.recognizeName(in: lineImage, pickKey: "F")
        while paddleResult.text.isEmpty && ContinuousClock.now < paddleDeadline {
            try await Task.sleep(for: .milliseconds(60))
            paddleResult = try await paddle.recognizeName(in: lineImage, pickKey: "F")
        }
        guard paddleResult.text == "薄荷", paddleResult.confidence >= 0.8 else {
            fatalError("Paddle 单行中文识别失败：\(paddleResult.text) · \(paddleResult.confidence)")
        }
        var paddleTimes: [Double] = []
        for _ in 0..<12 {
            let started = ContinuousClock.now
            let result = try await paddle.recognizeName(in: lineImage, pickKey: "F")
            guard result.text == "薄荷" else { fatalError("Paddle 持续识别结果变化") }
            paddleTimes.append(milliseconds(ContinuousClock.now - started))
        }
        print("Paddle 单行中文识别检查通过，稳态中位数 \(paddleTimes.sorted()[paddleTimes.count / 2]) ms")
        await paddle.close()

        let template = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(resources.appending(path: "F.png") as CFURL, nil)!, 0, nil)!
        var templatePixels = [UInt8](repeating: 0, count: template.width * template.height)
        templatePixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: template.width, height: template.height,
                                    bitsPerComponent: 8, bytesPerRow: template.width,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
            context.draw(template, in: CGRect(x: 0, y: 0, width: template.width, height: template.height))
        }
        var pixels = [UInt8](repeating: 0, count: 1920 * 1080)
        for row in 0..<template.height {
            for column in 0..<template.width {
                pixels[(400 + row) * 1920 + 1100 + column] = templatePixels[row * template.width + column]
            }
        }
        let image = CGImage(width: 1920, height: 1080, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: 1920,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                            provider: CGDataProvider(data: Data(pixels) as CFData)!, decode: nil,
                            shouldInterpolate: false, intent: .defaultIntent)!
        let recognizer = PickPromptRecognizer(resources: resources)
        let clock = ContinuousClock()
        let temporary = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let png = temporary.appending(path: "frame.png")
        var baseline = [Double]()
        for _ in 0..<8 {
            let start = clock.now
            let destination = CGImageDestinationCreateWithURL(png as CFURL, "public.png" as CFString, 1, nil)!
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { fatalError("PNG 编码失败") }
            let worker = Process()
            worker.executableURL = resources.appending(path: "Recognition/BetterFI.Mac.Recognition")
            worker.arguments = [png.path, resources.appending(path: "F.png").path]
            let output = Pipe()
            worker.standardOutput = output
            try worker.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            worker.waitUntilExit()
            guard worker.terminationStatus == 0, try JSONDecoder().decode(PickPrompt.self, from: data).detected else {
                fatalError("单次进程基线未命中模板")
            }
            let elapsed = clock.now - start
            baseline.append(Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15)
        }
        print("同帧 PNG 与单次进程基线平均 ms: \(baseline.reduce(0, +) / Double(baseline.count))")
        var samples = [Double]()
        for index in 0..<21 {
            let start = clock.now
            let result = try await recognizer.detect(in: image)
            guard result.detected else { fatalError("真实模板在 Swift 灰度管道中未命中: \(result.score)") }
            let elapsed = clock.now - start
            let ms = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
            if index == 0 { print("首帧 ms: \(ms)") }
            else { samples.append(ms) }
        }
        print("后续帧平均 ms: \(samples.reduce(0, +) / Double(samples.count))")

        // 按连续取帧的 BGRA 格式和留边布局提供像素，CGImage 故意为空白以排除回退路径。
        var sourceBuffer: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, 1968, 1100, kCVPixelFormatType_32BGRA, nil, &sourceBuffer) == kCVReturnSuccess,
              let sourceBuffer, CVPixelBufferLockBaseAddress(sourceBuffer, []) == kCVReturnSuccess else {
            fatalError("无法准备 BGRA 取帧测试缓冲")
        }
        let rawBounds = CGRect(x: 24, y: 10, width: 1920, height: 1080)
        let rawContext = CGContext(data: CVPixelBufferGetBaseAddress(sourceBuffer), width: 1968, height: 1100,
                                   bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(sourceBuffer),
                                   space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        rawContext.draw(image, in: rawBounds)
        rawContext.flush()
        CVPixelBufferUnlockBaseAddress(sourceBuffer, [])
        let rawPixels = PickFramePixels(buffer: sourceBuffer, content: rawBounds)
        let placeholder = CGContext(data: nil, width: 1920, height: 1080, bitsPerComponent: 8, bytesPerRow: 1920,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!.makeImage()!
        let rawMatch = try await recognizer.detect(in: placeholder, pixels: rawPixels)
        guard rawMatch.detected, rawMatch.x == 1100, rawMatch.y == 400 else {
            fatalError("BGRA 取帧灰度转换或有效内容坐标异常：\(rawMatch)")
        }
        print("连续取帧的原始 BGRA 与留边裁剪检查通过")

        // 通过 Swift 裁剪和流协议验证搜索区的上下边缘，避免改变提示坐标。
        for y in [315, 775 - template.height] {
            let edgeContext = CGContext(data: nil, width: 1920, height: 1080, bitsPerComponent: 8,
                                        bytesPerRow: 1920, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
            edgeContext.draw(template, in: CGRect(x: 1100, y: 1080 - y - template.height,
                                                   width: template.width, height: template.height))
            let edge = try await recognizer.detect(in: edgeContext.makeImage()!)
            guard edge.detected, edge.x == 1100, edge.y == y else {
                fatalError("识别区域上下边缘或原图坐标异常：\(edge)")
            }
        }
        print("流式裁剪的搜索区域边缘与原图坐标检查通过")

        // 手动连接可能先收到窗口缩略状态的截图，恢复尺寸后应继续识别。
        let thumbnail = CGContext(data: nil, width: 288, height: 300, bitsPerComponent: 8, bytesPerRow: 288,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!.makeImage()!
        do {
            _ = try await recognizer.detect(in: thumbnail)
            fatalError("窗口缩略图进入了拾取识别")
        } catch let error as PickPromptRecognizer.UnsupportedFrameSize {
            guard error.width == 288, error.height == 300 else { fatalError("未保留异常截图的实际尺寸") }
        }
        guard try await recognizer.detect(in: image).detected else { fatalError("窗口恢复后未能继续识别") }
        print("缩略画面跳过与恢复识别检查通过")
        await recognizer.close()
        let resized = CGContext(data: nil, width: 2880, height: 1620, bitsPerComponent: 8, bytesPerRow: 2880,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
        resized.draw(image, in: CGRect(x: 0, y: 0, width: 2880, height: 1620))
        let scaledFont = CTFontCreateWithName("PingFang SC" as CFString, 34, nil)
        let scaledText = NSAttributedString(string: "风车菊", attributes: [
            .font: scaledFont,
            .foregroundColor: NSColor.white
        ])
        resized.textPosition = CGPoint(x: 1802, y: 982)
        CTLineDraw(CTLineCreateWithAttributedString(scaledText), resized)
        let scaledImage = resized.makeImage()!
        let scaledMatch = try await recognizer.detect(in: scaledImage)
        guard scaledMatch.detected, !scaledMatch.isExcludedIcon,
              abs(scaledMatch.x - 1650) <= 2, abs(scaledMatch.y - 600) <= 2 else {
            fatalError("缩放后的 F 提示未命中原始截图坐标：\(scaledMatch)")
        }
        var prefetched = try await recognizer.detect(in: scaledImage, needsName: true)
        let prefetchedDeadline = ContinuousClock.now + .seconds(3)
        while prefetched.text.isEmpty && ContinuousClock.now < prefetchedDeadline {
            try await Task.sleep(for: .milliseconds(60))
            prefetched = try await recognizer.detect(in: scaledImage, needsName: true)
        }
        guard prefetched.text == "风车菊", prefetched.confidence > 0 else {
            fatalError("单次请求未返回预取名称：\(prefetched.text)")
        }
        let scaledName = try await ItemNameRecognizer().recognize(in: scaledImage, prompt: scaledMatch, paddle: recognizer)
        guard scaledName.text == "风车菊", !flowerFilter.decide(scaledName.text).shouldPick else {
            fatalError("高分辨率拾取名称首字识别或过滤失败：\(scaledName.text)")
        }
        var combinedTimes: [Double] = []
        for _ in 0..<20 {
            let started = clock.now
            let result = try await recognizer.detect(in: scaledImage, needsName: true)
            guard result.text == "风车菊" else { fatalError("单次请求的名称发生变化") }
            combinedTimes.append(milliseconds(clock.now - started))
        }
        print("高分辨率画面完整识别并过滤风车菊检查通过，提示与名称同请求中位数 \(combinedTimes.sorted()[combinedTimes.count / 2]) ms")

        for (item, expectedEngine) in [("树莓", "Yap"), ("进入靶场", "Paddle")] {
            let nameContext = CGContext(data: nil, width: 1920, height: 1080, bitsPerComponent: 8, bytesPerRow: 1920,
                                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
            nameContext.draw(image, in: CGRect(x: 0, y: 0, width: 1920, height: 1080))
            let attributes: [NSAttributedString.Key: Any] = [
                .font: CTFontCreateWithName("PingFang SC" as CFString, 28, nil), .foregroundColor: NSColor.white
            ]
            nameContext.textPosition = CGPoint(x: 1210, y: 653)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: item, attributes: attributes)), nameContext)
            let nameImage = nameContext.makeImage()!
            let match = try await recognizer.detect(in: nameImage, needsName: true)
            guard match.text == item, match.nameEngine == expectedEngine, match.nameHasVisibleText == true else {
                fatalError("名称专用模型或 Paddle 回退异常：\(item) · \(match)")
            }
            let paddleOnly = try await recognizer.detect(in: nameImage, needsName: true, ocrEngine: .paddle)
            guard paddleOnly.text == item, paddleOnly.nameEngine == "Paddle" else {
                fatalError("指定 Paddle 后使用了其他引擎或缓存：\(paddleOnly)")
            }
            let yapOnly = try await recognizer.detect(in: nameImage, needsName: true, ocrEngine: .yap)
            if expectedEngine == "Yap" {
                guard yapOnly.text == item, yapOnly.nameEngine == "Yap" else {
                    fatalError("指定 Yap 后使用了其他引擎或缓存：\(yapOnly)")
                }
            } else {
                guard yapOnly.text.isEmpty, yapOnly.nameAttempted == true else {
                    fatalError("指定 Yap 后仍回退到 Paddle：\(yapOnly)")
                }
            }
            let automatic = try await recognizer.detect(in: nameImage, needsName: true, ocrEngine: .automatic)
            guard automatic.text == item, automatic.nameEngine == expectedEngine else {
                fatalError("恢复自动切换后仍受其他模式的缓存影响：\(automatic)")
            }
        }
        print("自动切换、手动 Yap 和 Paddle 以及跨模式缓存检查通过")
        let blankName = try await recognizer.detect(in: image, needsName: true)
        guard blankName.detected, blankName.text.isEmpty, blankName.nameHasVisibleText == false else {
            fatalError("只出现拾取键时，名称区应报告尚无明显文字")
        }

        var brightBackground = pixels
        for row in 398..<405 {
            for column in 1214..<1221 {
                brightBackground[row * 1920 + column] = 190
            }
        }
        let backgroundFrame = CGImage(width: 1920, height: 1080, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: 1920,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                                      provider: CGDataProvider(data: Data(brightBackground) as CFData)!, decode: nil,
                                      shouldInterpolate: false, intent: .defaultIntent)!
        let backgroundPrompt = try await recognizer.detect(in: backgroundFrame)
        guard backgroundPrompt.detected, backgroundPrompt.isTransitioning else { fatalError("静止背景误判未复现") }
        let firstPick = try await PickFrameRunner.run(prompt: backgroundPrompt, isForeground: { true }) { }
        let stableBackgroundPrompt = try await recognizer.detect(in: backgroundFrame)
        guard stableBackgroundPrompt.detected, !stableBackgroundPrompt.isTransitioning else {
            fatalError("相同明亮背景未在下一帧恢复稳定")
        }
        let stablePick = try await PickFrameRunner.run(prompt: stableBackgroundPrompt, isForeground: { true }) { }
        let stillWaiting = try await PickFrameRunner.run(prompt: backgroundPrompt, transitionAge: .milliseconds(49),
                                                          isForeground: { true }) { }
        let cappedPick = try await PickFrameRunner.run(prompt: backgroundPrompt, transitionAge: .milliseconds(50),
                                                       isForeground: { true }) { }
        guard !firstPick, stablePick, !stillWaiting, cappedPick else { fatalError("静止背景过渡帧或稳定帧判断失效") }
        print("静止背景首帧拦截、下一帧恢复及过渡超时检查通过")

        // 动画等待到期后的首次请求应返回名称，不再回到 Swift 发第二次 OCR 请求。
        let transitionContext = CGContext(data: nil, width: 1920, height: 1080, bitsPerComponent: 8, bytesPerRow: 1920,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
        transitionContext.draw(backgroundFrame, in: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        transitionContext.textPosition = CGPoint(x: 1210, y: 640)
        CTLineDraw(CTLineCreateWithAttributedString(attributed), transitionContext)
        let transitionFrame = transitionContext.makeImage()!
        _ = try await recognizer.detect(in: ocrImage)
        let waiting = try await recognizer.detect(in: transitionFrame, needsName: true)
        _ = try await recognizer.detect(in: ocrImage)
        let expired = try await recognizer.detect(in: transitionFrame, needsName: true, transitionWaitExpired: true)
        guard waiting.isTransitioning, waiting.text.isEmpty, waiting.nameAttempted != true,
              expired.isTransitioning, expired.text == "薄荷", expired.nameAttempted == true else {
            fatalError("过渡等待与同请求 OCR 的时序异常：\(waiting), \(expired)")
        }
        print("动画等待到期后同次请求返回名称检查通过")
        await recognizer.close()
        let blank = CGContext(data: nil, width: 1920, height: 1080, bitsPerComponent: 8, bytesPerRow: 1920,
                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
        let negative = try await recognizer.detect(in: blank.makeImage()!)
        guard !negative.detected else { fatalError("空白帧误命中") }
        let scrollContext = CGContext(data: nil, width: 1920, height: 1080, bitsPerComponent: 8,
                                      bytesPerRow: 1920 * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        scrollContext.setFillColor(NSColor.black.cgColor)
        scrollContext.fill(CGRect(x: 0, y: 0, width: 1920, height: 1080))
        func fillScrollPixel(y: Int, color: NSColor) {
            scrollContext.setFillColor(color.cgColor)
            scrollContext.fill(CGRect(x: 1062, y: 1080 - y - 1, width: 1, height: 1))
        }
        fillScrollPixel(y: 524, color: .white)
        fillScrollPixel(y: 537, color: NSColor(calibratedRed: 1, green: 233 / 255.0, blue: 44 / 255.0, alpha: 1))
        fillScrollPixel(y: 554, color: .white)
        let scrollMatch = try await recognizer.detect(in: scrollContext.makeImage()!)
        guard !scrollMatch.detected, scrollMatch.requiresScroll else {
            fatalError("滚动图标采样或协议传递失败：\(scrollMatch)")
        }
        fillScrollPixel(y: 537, color: .red)
        let redMatch = try await recognizer.detect(in: scrollContext.makeImage()!)
        guard !redMatch.requiresScroll else { fatalError("红色背景误触发列表滚动") }
        print("滚动图标黄白采样与识别协议检查通过")
        await recognizer.close()
        let pending = Task { try await recognizer.detect(in: image) }
        pending.cancel()
        do { _ = try await pending.value; fatalError("取消未生效") }
        catch is CancellationError { print("重复帧、缩放、空白帧、关闭后重启与取消检查通过") }
        await recognizer.close()

        let fakeResources = temporary.appending(path: "fake")
        try FileManager.default.createDirectory(at: fakeResources.appending(path: "Recognition"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: resources.appending(path: "F.png"),
                                         to: fakeResources.appending(path: "F.png"))
        let executable = fakeResources.appending(path: "Recognition/BetterFI.Mac.Recognition")
        try Data("#!/bin/sh\nexec /bin/sleep 30\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let stalled = PickPromptRecognizer(resources: fakeResources)
        let interrupted = Task { try await stalled.detect(in: image) }
        try await Task.sleep(for: .milliseconds(100))
        interrupted.cancel()
        do { _ = try await interrupted.value; fatalError("处理中取消未生效") }
        catch is CancellationError { print("处理中取消检查通过") }
        do { _ = try await stalled.detect(in: image); fatalError("识别超时未生效") }
        catch {
            guard error.localizedDescription.contains("超时") else { throw error }
            print("识别超时检查通过")
        }
        await stalled.close()
    }

    /// 复现专辑图标贴近顶部时的 OCR 区域，并确认裁剪后仍可识别标题。
    private static func checkCaptureActivity() {
        let start = ContinuousClock.now
        var capture = PickFrameStream.Activity(at: start)
        capture.receiveIdle()
        precondition(!capture.isReceiving(at: start + .seconds(1)), "无画面的 idle 不能维持截图流")
        precondition(capture.receiveFrame(at: start))
        let generation = capture.generation
        let silent = start + .seconds(1)
        precondition(capture.shouldKeepRunning(at: silent, movementKeyIsHeld: true)
                        && !capture.canUseFrame(generation: generation, at: silent),
                     "无回调时继续等待同一条流，但不能使用过期帧")
        capture.receiveIdle()
        let afterIdle = start + .seconds(3)
        precondition(capture.isReceiving(at: afterIdle) && capture.canUseFrame(generation: generation, at: afterIdle))
        capture.interrupt(at: afterIdle)
        precondition(capture.isReceiving(at: afterIdle) && !capture.canUseFrame(generation: generation, at: afterIdle))
        capture.interrupt(at: afterIdle + .milliseconds(500))
        let timedOut = afterIdle + .seconds(1)
        precondition(!capture.shouldKeepRunning(at: timedOut, movementKeyIsHeld: false), "松开方向键后允许重连")
        precondition(capture.shouldKeepRunning(at: timedOut, movementKeyIsHeld: true)
                        && !capture.canUseFrame(generation: capture.generation, at: timedOut),
                     "按住方向键期间避免主动停流，旧帧仍不可用")
        precondition(!capture.shouldKeepRunning(at: afterIdle + .seconds(3), movementKeyIsHeld: true),
                     "移动中也不能无限等待无回调的流")
        precondition(capture.receiveFrame(at: afterIdle + .milliseconds(600)))
        precondition(capture.canUseFrame(generation: capture.generation, at: afterIdle + .seconds(1)))
        precondition(!capture.canUseFrame(generation: generation, at: afterIdle + .seconds(1)), "恢复后拒绝中断前的帧")
        capture.stop()
        precondition(!capture.receiveFrame(at: timedOut) && !capture.shouldKeepRunning(at: timedOut, movementKeyIsHeld: true),
                     "已经被系统停止的流必须结束")
        print("持续取帧静止保活、旧帧失效、移动中硬超时与停流检查通过")
    }

    private static func checkAlbumTitleBounds() async throws {
        let context = CGContext(data: nil, width: 1000, height: 600, bitsPerComponent: 8, bytesPerRow: 1000,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 1000, height: 600))
        context.textPosition = CGPoint(x: 65, y: 554)
        let text = NSAttributedString(string: "All Songs", attributes: [
            .font: CTFontCreateWithName("Helvetica" as CFString, 30, nil), .foregroundColor: NSColor.white
        ])
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
        let reader = MapTextReader()
        let image = context.makeImage()!
        let clipped = try await reader.find(["All Songs"], in: image,
                                            region: CGRect(x: 0.04, y: 0.888333, width: 0.32, height: 0.13))
        let outside = try await reader.find(["All Songs"], in: image,
                                            region: CGRect(x: 0.04, y: 1.05, width: 0.32, height: 0.13))
        guard clipped != nil, outside == nil else { fatalError("专辑标题 OCR 边界裁剪错误") }
        print("千音雅集专辑标题 OCR 越界回归通过")
    }

    /// 复现图标缺失的专辑画面，以及搜索范围内外的同名文字。
    private static func checkAlbumPlayEntry() async throws {
        let context = CGContext(data: nil, width: 1200, height: 750, bitsPerComponent: 8, bytesPerRow: 1200,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 1200, height: 750))
        let attributes: [NSAttributedString.Key: Any] = [
            .font: CTFontCreateWithName("PingFang SC" as CFString, 32, nil), .foregroundColor: NSColor.white
        ]
        context.textPosition = CGPoint(x: 615, y: 54)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "创作曲谱", attributes: attributes)), context)
        context.textPosition = CGPoint(x: 900, y: 570)
        let play = CTLineCreateWithAttributedString(NSAttributedString(string: "前往演奏", attributes: attributes))
        CTLineDraw(play, context)
        let reader = MapTextReader()
        let outside = try await MusicAlbumEntry.findText(in: context.makeImage()!, using: reader)
        context.textPosition = CGPoint(x: 955, y: 54)
        CTLineDraw(play, context)
        let entry = try await MusicAlbumEntry.findText(in: context.makeImage()!, using: reader)
        guard outside == nil, let entry, (0.79...0.92).contains(entry.x), (0.85...0.96).contains(entry.y) else {
            fatalError("千音雅集专辑未定位右下角的前往演奏按钮")
        }
        print("千音雅集专辑前往演奏按钮文字定位通过")
    }

    /// 改变控件位置并放入相似标签，验证点击点随实际布局移动。
    private static func checkAlbumDifficultyAndStart() async throws {
        let reader = MapTextReader()
        for offset in [CGFloat.zero, 105] {
            let context = CGContext(data: nil, width: 1200, height: 750, bitsPerComponent: 8, bytesPerRow: 1200,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            context.setFillColor(gray: 0, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 1200, height: 750))
            let attributes: [NSAttributedString.Key: Any] = [
                .font: CTFontCreateWithName("PingFang SC" as CFString, 35, nil), .foregroundColor: NSColor.white
            ]
            func draw(_ text: String, x: CGFloat, y: CGFloat) {
                context.textPosition = CGPoint(x: x, y: y)
                CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes)), context)
            }
            draw("传说故事", x: 200, y: 500)
            draw("传说", x: 760 + offset, y: 420 + offset / 3)
            draw("大师", x: 580, y: 420 + offset / 3)
            draw("开始演奏设置", x: 300, y: 110)
            let readerImage = context.makeImage()!
            let startOnSettings = try await MusicAlbumEntry.findStart(in: readerImage, using: reader)
            draw("开始演奏", x: 550 + offset, y: 43)
            let image = context.makeImage()!
            let difficulty = try await MusicAlbumEntry.findDifficulty(.legendary, in: image, using: reader)
            let start = try await MusicAlbumEntry.findStart(in: image, using: reader)
            guard startOnSettings == nil, let difficulty, let start,
                  abs(difficulty.x - Double((795 + offset) / 1200)) < 0.026,
                  abs(difficulty.y - (1 - Double((437 + offset / 3) / 750))) < 0.027,
                  abs(start.x - Double((620 + offset) / 1200)) < 0.031, (0.89...0.96).contains(start.y) else {
                fatalError("千音雅集难度和开始按钮未按实际文字位置定位")
            }
        }
        print("千音雅集难度和开始演奏按钮的布局变化回归通过")
    }

    /// 用合成 BGRA 帧验证坐标、通道、和弦和长按，不捕获游戏也不发送按键。
    private static func checkMusicNotes() {
        let playing: [UInt8] = [208, 230, 210, 255, 230, 250]
        let fullFrame = makeMusicFrame(region: CGRect(x: 0, y: 0, width: 1920, height: 1200), blue: playing)
        let paddedFrame = makeMusicFrame(region: CGRect(x: 0, y: 56, width: 1831, height: 1144), blue: playing)
        let noisyFrame = makeMusicFrame(region: CGRect(x: 0, y: 56, width: 1831, height: 1144),
                                        blue: playing, centerNoise: [255, 30, 255, 30, 30, 30])
        for frame in [fullFrame, paddedFrame, noisyFrame] {
            guard let sampled = MusicNoteDetector.sample(frame), sampled.map(\.center) == playing,
                  sampled.allSatisfy({ $0.leading == SIMD4(177, 180, 183, 186) && $0.trailing == SIMD4(197, 200, 203, 206) }) else {
                fatalError("音游三段取色、单像素异常过滤或透明留边坐标换算错误")
            }
        }

        func samples(_ blue: [UInt8], leading: UInt8 = 180, trailing: UInt8 = 200) -> [MusicNoteDetector.Sample] {
            blue.enumerated().map { index, center in
                MusicNoteDetector.Sample(leading: SIMD4(repeating: index == 0 ? leading : 180), center: center,
                                         trailing: SIMD4(repeating: index == 0 ? trailing : 200))
            }
        }

        var detector = MusicNoteDetector()
        let idle = [UInt8](repeating: 220, count: 6)
        guard detector.update(samples: samples(playing), at: .zero).isEmpty, !detector.isArmed,
              detector.update(samples: samples(idle), at: .milliseconds(5)).isEmpty, detector.isArmed,
              detector.update(samples: samples(playing), at: .milliseconds(10)) == [.press(0), .press(2)],
              detector.update(samples: samples(idle), at: .milliseconds(23)).isEmpty,
              detector.update(samples: samples(playing), at: .milliseconds(46)).isEmpty,
              detector.update(samples: samples(idle), at: .milliseconds(180)) == [.release(0), .release(2)],
              detector.update(samples: samples(playing), at: .milliseconds(210)) == [.press(0), .press(2)] else {
            fatalError("音游空闲校验、和弦、长按或重复触发状态错误")
        }

        var staggered = MusicNoteDetector()
        guard staggered.update(samples: samples([220, 219, 220, 219, 220, 219]), at: .zero).isEmpty,
              staggered.missingIdleLanes == [1, 3, 5], !staggered.isArmed,
              staggered.update(samples: samples([205, 220, 219, 220, 219, 220]), at: .milliseconds(10)) == [.press(0)],
              staggered.isArmed,
              staggered.update(samples: samples(playing), at: .milliseconds(20)) == [.press(2)] else {
            fatalError("各轨道应当独立完成校准并立即响应")
        }
        var dense = MusicNoteDetector()
        let hit: [UInt8] = [205, 220, 220, 220, 220, 220]
        let jitter: [UInt8] = [216, 220, 220, 220, 220, 220]
        guard dense.update(samples: samples(idle), at: .zero).isEmpty,
              dense.update(samples: samples(jitter), at: .milliseconds(5)).isEmpty,
              dense.update(samples: samples(hit), at: .milliseconds(10)) == [.press(0)],
              dense.update(samples: samples(jitter), at: .milliseconds(46)).isEmpty,
              dense.update(samples: samples(idle), at: .milliseconds(48)) == [.release(0)],
              dense.update(samples: samples(hit), at: .milliseconds(60)) == [.press(0)] else {
            fatalError("判定点亮度抖动导致误触，或相隔 50 毫秒的同轨音符未分别触发")
        }

        var fastHold = MusicNoteDetector()
        guard fastHold.update(samples: samples(idle), at: .zero).isEmpty,
              fastHold.update(samples: samples(idle, leading: 120), at: .milliseconds(16)).isEmpty,
              fastHold.update(samples: samples(jitter, leading: 120, trailing: 140), at: .milliseconds(32)) == [.press(0)],
              fastHold.update(samples: samples(hit), at: .milliseconds(48)).isEmpty,
              fastHold.update(samples: samples(hit), at: .milliseconds(64)).isEmpty,
              fastHold.update(samples: samples(idle), at: .milliseconds(80)).isEmpty,
              fastHold.update(samples: samples(hit), at: .milliseconds(96)).isEmpty,
              fastHold.update(samples: samples(idle), at: .milliseconds(112)).isEmpty,
              fastHold.update(samples: samples(idle), at: .milliseconds(128)) == [.release(0)] else {
            fatalError("高速长音跨线漏触发，或中途亮一帧就松键")
        }

        var stale = MusicNoteDetector()
        guard stale.update(samples: samples(idle), at: .zero).isEmpty,
              stale.update(samples: samples(idle, leading: 120), at: .milliseconds(78), displayedAt: .milliseconds(16)).isEmpty,
              stale.update(samples: samples(idle, trailing: 140), at: .milliseconds(80)).isEmpty else {
            fatalError("间隔过久的上下采样不能拼成同一个音符")
        }

        func onFirstLane(_ sample: MusicNoteDetector.Sample) -> [MusicNoteDetector.Sample] {
            var frame = samples(idle)
            frame[0] = sample
            return frame
        }
        let idleLeading = SIMD4<UInt8>(repeating: 180)
        let idleTrailing = SIMD4<UInt8>(repeating: 200)
        let farAbove = SIMD4<UInt8>(180, 180, 126, 120)
        let farBelow = SIMD4<UInt8>(200, 200, 128, 135)
        var fastCrossing = MusicNoteDetector()
        guard fastCrossing.update(samples: samples(idle), at: .zero).isEmpty,
              fastCrossing.update(samples: onFirstLane(.init(leading: farAbove, center: 220, trailing: idleTrailing)),
                                  at: .milliseconds(16)).isEmpty,
              fastCrossing.update(samples: onFirstLane(.init(leading: idleLeading, center: 216, trailing: farBelow)),
                                  at: .milliseconds(32)) == [.press(0)] else {
            fatalError("高速音符跨过旧的近距采样时应由远距采样补判")
        }
        var background = MusicNoteDetector()
        guard background.update(samples: samples(idle), at: .zero).isEmpty,
              background.update(samples: onFirstLane(.init(leading: farAbove, center: 220, trailing: idleTrailing)),
                                at: .milliseconds(16)).isEmpty,
              background.update(samples: onFirstLane(.init(leading: farAbove, center: 220, trailing: farBelow)),
                                at: .milliseconds(32)).isEmpty,
              background.update(samples: onFirstLane(.init(leading: farAbove, center: 220, trailing: idleTrailing)),
                                at: .milliseconds(48)).isEmpty,
              background.update(samples: onFirstLane(.init(leading: farAbove, center: 220, trailing: farBelow)),
                                at: .milliseconds(64)).isEmpty else {
            fatalError("判定线未变时，上下采样带反复合并不应按键")
        }
        var farNoise = MusicNoteDetector()
        let oneDarkRow = SIMD4<UInt8>(180, 180, 180, 120)
        guard farNoise.update(samples: samples(idle), at: .zero).isEmpty,
              farNoise.update(samples: onFirstLane(.init(leading: oneDarkRow, center: 220, trailing: idleTrailing)),
                              at: .milliseconds(16)).isEmpty,
              farNoise.update(samples: onFirstLane(.init(leading: idleLeading, center: 220, trailing: farBelow)),
                              at: .milliseconds(32)).isEmpty else {
            fatalError("远处单行变化不应误触发高速音符")
        }

        let longBody = onFirstLane(.init(leading: farAbove, center: 205, trailing: idleTrailing))
        var tapToHold = MusicNoteDetector()
        guard tapToHold.update(samples: samples(idle), at: .zero).isEmpty,
              tapToHold.update(samples: samples(hit), at: .milliseconds(16)) == [.press(0)],
              tapToHold.update(samples: samples(idle), at: .milliseconds(32)) == [.release(0)],
              tapToHold.update(samples: longBody, at: .milliseconds(48)) == [.press(0)],
              tapToHold.update(samples: samples(idle), at: .milliseconds(64)).isEmpty,
              tapToHold.update(samples: longBody, at: .milliseconds(100)).isEmpty,
              tapToHold.update(samples: samples(idle), at: .milliseconds(112)).isEmpty,
              tapToHold.update(samples: samples(idle), at: .milliseconds(128)) == [.release(0)] else {
            fatalError("短音松键后应能立刻按下同轨长音，并抗住中途亮帧")
        }
        // 实机 L 轨采样：上一键的亮光消退期间越过绝对阈值，下一帧才出现新的音符。
        var fading = MusicNoteDetector()
        let trackIdle = onFirstLane(.init(leading: .init(238, 237, 104, 98), center: 236,
                                          trailing: .init(236, 241, 88, 87)))
        let beforeThreshold = onFirstLane(.init(leading: .init(223, 223, 127, 113), center: 221,
                                                trailing: .init(221, 227, 98, 79)))
        let afterThreshold = onFirstLane(.init(leading: .init(221, 221, 113, 95), center: 219,
                                               trailing: .init(220, 226, 93, 77)))
        let nextHead = onFirstLane(.init(leading: .init(180, 182, 139, 137), center: 159,
                                         trailing: .init(159, 195, 89, 74)))
        guard fading.update(samples: trackIdle, at: .zero).isEmpty,
              fading.update(samples: beforeThreshold, at: .milliseconds(16)).isEmpty,
              fading.update(samples: afterThreshold, at: .milliseconds(32)).isEmpty,
              fading.update(samples: afterThreshold, at: .milliseconds(48)).isEmpty,
              fading.update(samples: nextHead, at: .milliseconds(64)) == [.press(0)] else {
            fatalError("应过滤键效消退及其重复帧，并及时按下同轨随后到来的音符")
        }
        // 实机 A 轨长音头部后出现三个亮帧，随后才是持续的长音主体。
        var headGap = MusicNoteDetector()
        let bright = onFirstLane(.init(leading: .init(repeating: 255), center: 235, trailing: .init(repeating: 255)))
        let head = onFirstLane(.init(leading: .init(160, 159, 156, 161), center: 156,
                                     trailing: .init(156, 132, 71, 70)))
        let body = onFirstLane(.init(leading: .init(157, 157, 163, 115), center: 156,
                                     trailing: .init(165, 156, 151, 102)))
        guard headGap.update(samples: bright, at: .zero).isEmpty,
              headGap.update(samples: head, at: .milliseconds(16)) == [.press(0)],
              headGap.update(samples: head, at: .milliseconds(33)).isEmpty,
              headGap.update(samples: bright, at: .milliseconds(50)).isEmpty,
              headGap.update(samples: bright, at: .milliseconds(66)).isEmpty,
              headGap.update(samples: bright, at: .milliseconds(83)).isEmpty,
              headGap.update(samples: body, at: .milliseconds(100)).isEmpty,
              headGap.update(samples: body, at: .milliseconds(749)).isEmpty,
              headGap.update(samples: bright, at: .milliseconds(766)).isEmpty,
              headGap.update(samples: bright, at: .milliseconds(783)) == [.release(0)] else {
            fatalError("长音头部和主体之间的短暂亮帧不应松键，主体结束后应正常松键")
        }
        var noBody = MusicNoteDetector()
        guard noBody.update(samples: bright, at: .zero).isEmpty,
              noBody.update(samples: head, at: .milliseconds(16)) == [.press(0)],
              noBody.update(samples: bright, at: .milliseconds(33)).isEmpty,
              noBody.update(samples: bright, at: .milliseconds(116)).isEmpty,
              noBody.update(samples: bright, at: .milliseconds(133)) == [.release(0)] else {
            fatalError("疑似长音的主体未出现时应按时松键")
        }
        print("千音雅集多高度取样、高速长音、松键确认、和弦与同轨短音接长音检查通过")
    }

    /// 校验暂停图标存在时才采集按键，切到菜单后不读取仍然亮着的判定点。
    private static func checkMusicPlayMarker() {
        let rect = CGRect(x: 1800, y: 46, width: 32, height: 32)
        let normalized = CGRect(x: rect.minX / 1920, y: rect.minY / 1200, width: rect.width / 1920, height: rect.height / 1200)
        let values = [UInt8](repeating: 230, count: 6)
        let full = CGRect(x: 0, y: 0, width: 1920, height: 1200)
        let padded = CGRect(x: 0, y: 56, width: 1831, height: 1144)
        let source = makeMusicFrame(region: full, blue: values, pauseRect: rect)
        let faded = makeMusicFrame(region: full, blue: values, pauseRect: rect, pauseBrightness: 0.4)
        let withoutMarker = makeMusicFrame(region: full, blue: values)
        func image(of buffer: CVPixelBuffer) -> CGImage {
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: 1920, height: 1200,
                                    bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            return context.makeImage()!
        }
        guard let marker = MusicPlayMarker(image: image(of: source), bounds: normalized),
              MusicNoteDetector.sample(source, marker: marker)?.count == 6,
              MusicNoteDetector.sample(makeMusicFrame(region: padded, blue: values, pauseRect: rect), marker: marker)?.count == 6,
              MusicNoteDetector.sample(withoutMarker, marker: marker)?.isEmpty == true,
              let fadedMarker = MusicPlayMarker(image: image(of: faded), bounds: normalized),
              MusicNoteDetector.sample(source, marker: fadedMarker)?.count == 6,
              MusicNoteDetector.sample(withoutMarker, marker: fadedMarker)?.isEmpty == true else {
            fatalError("千音雅集未正确区分演奏、透明留边和离开演奏页面")
        }
        print("千音雅集逐帧演奏界面校验通过")
    }

    /// 按给定区域生成不透明游戏内容，缓冲区的其余位置保持透明。
    private static func makeMusicFrame(region: CGRect, blue: [UInt8], centerNoise: [UInt8]? = nil,
                                       pauseRect: CGRect? = nil, pauseBrightness: Double = 1) -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let width = 1920
        let height = 1200
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess,
              let buffer, CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess,
              let base = CVPixelBufferGetBaseAddress(buffer) else { fatalError("无法创建音游测试帧") }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        base.initializeMemory(as: UInt8.self, repeating: 0, count: bytesPerRow * height)
        for row in Int(region.minY)..<Int(region.maxY) {
            let firstPixel = base.advanced(by: row * bytesPerRow + Int(region.minX) * 4)
            firstPixel.initializeMemory(as: UInt8.self, repeating: 255, count: Int(region.width) * 4)
        }
        if let pauseRect {
            let scaleX = region.width / 1920
            let scaleY = region.height / 1200
            let firstX = Int((region.minX + pauseRect.minX * scaleX).rounded())
            let firstY = Int((region.minY + pauseRect.minY * scaleY).rounded())
            let markerWidth = Int((pauseRect.width * scaleX).rounded())
            let markerHeight = Int((pauseRect.height * scaleY).rounded())
            for row in 0..<markerHeight {
                for column in 0..<markerWidth {
                    let isBar = (4..<28).contains(row * 32 / markerHeight) &&
                        ((7..<12).contains(column * 32 / markerWidth) || (20..<25).contains(column * 32 / markerWidth))
                    let pixel = base.advanced(by: (firstY + row) * bytesPerRow + (firstX + column) * 4)
                    let value = UInt8((isBar ? 50 : 235) * pauseBrightness)
                    pixel.initializeMemory(as: UInt8.self, repeating: value, count: 3)
                }
            }
        }
        let positions = [(325.0, 1027.0), (582.0, 1027.0), (836.0, 1030.0), (1088.0, 1030.0), (1339.0, 1028.0), (1591.0, 1030.0)]
        for (index, (calibratedX, calibratedY)) in positions.enumerated() {
            let column = Int((region.minX + calibratedX * region.width / 1920).rounded())
            let row = Int((region.minY + calibratedY * region.height / 1200).rounded())
            let pixel = base.advanced(by: row * bytesPerRow + column * 4).assumingMemoryBound(to: UInt8.self)
            for offset in [-bytesPerRow, -4, 0, 4, bytesPerRow] { pixel[offset] = blue[index] }
            if let centerNoise { pixel[0] = centerNoise[index] }
            for (tap, distance) in [7.0, 12, 22, 34].enumerated() {
                let bandDelta = Int((distance * region.height / 1200).rounded()) * bytesPerRow
                for offset in [-4, 0, 4] {
                    pixel[offset - bandDelta] = UInt8(177 + tap * 3)
                    pixel[offset + bandDelta] = UInt8(197 + tap * 3)
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }
}
