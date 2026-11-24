#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

MainActor.assumeIsolated {
    if CommandLine.arguments.dropFirst().contains("--help") {
        print("进入千音雅集演奏界面后运行脚本，在 20 秒内手动切回原神。")
        print("提示框选时先点游戏画面的左上角和右下角，再按 A → S → D → J → K → L 取点。")
        print("传入 --manual 可直接使用手动框选。")
        print("按 Esc 取消。完成后坐标会写入 /tmp/betterfi-music-points.json。")
    } else {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = CalibratorDelegate(manualBounds: CommandLine.arguments.dropFirst().contains("--manual"))
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

/// 管理游戏窗口定位、取点层和结果输出。
@MainActor
final class CalibratorDelegate: NSObject, NSApplicationDelegate {
    private let keys = ["A", "S", "D", "J", "K", "L"]
    private let manualBounds: Bool
    private var window: CalibrationWindow?

    init(manualBounds: Bool) {
        self.manualBounds = manualBounds
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let game = gameApplication() else {
            print("没有检测到原神进程。请先启动游戏并进入演奏界面。")
            NSApp.terminate(nil)
            return
        }

        print("请在 20 秒内手动切回原神演奏界面。")
        Task { await waitForGame(processID: game.processIdentifier) }
    }

    /// 先等用户切回游戏，再在当前桌面查找真实游戏窗口。
    private func waitForGame(processID: pid_t) async {
        let deadline = ContinuousClock.now + .seconds(20)
        var foregroundSince: ContinuousClock.Instant?
        while ContinuousClock.now < deadline {
            let now = ContinuousClock.now
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == processID {
                let since = foregroundSince ?? now
                foregroundSince = since
                if now - since >= .milliseconds(600) {
                    if !manualBounds, let frame = gameWindowFrame(processID: processID) {
                        let displayTop = CGDisplayBounds(CGMainDisplayID()).height
                        let content = CGRect(x: frame.minX, y: displayTop - frame.maxY,
                                             width: frame.width, height: frame.height)
                        showCalibration(in: content, selectBounds: false)
                        return
                    }
                    if manualBounds || now - since >= .seconds(2) {
                        let mouse = NSEvent.mouseLocation
                        if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main {
                            showCalibration(in: screen.frame, selectBounds: true)
                            return
                        }
                        break
                    }
                }
            } else {
                foregroundSince = nil
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
        print("取点层未打开。请重新运行脚本，并在 20 秒内切回原神演奏界面。")
        NSApp.terminate(nil)
    }

    /// 覆盖层只接收鼠标，点击位置按窗口内容归一化，不依赖 Retina 像素倍数。
    private func showCalibration(in frame: CGRect, selectBounds: Bool) {
        let overlay = CalibrationWindow(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                        backing: .buffered, defer: false)
        overlay.isReleasedWhenClosed = false
        overlay.hidesOnDeactivate = false
        overlay.isOpaque = false
        overlay.backgroundColor = .clear
        overlay.hasShadow = false
        overlay.level = .screenSaver
        overlay.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        overlay.ignoresMouseEvents = false

        let view = CalibrationView(keys: keys, selectBounds: selectBounds, onFinish: finish, onCancel: cancel)
        overlay.contentView = view
        overlay.orderFrontRegardless()
        overlay.makeKey()
        overlay.makeFirstResponder(view)
        window = overlay
    }

    /// 输出正常坐标、1920 宽度参考坐标和 JSON，方便直接写死或复核。
    private func finish(_ points: [CGPoint], size: CGSize) {
        guard points.count == keys.count else { return }
        if points.map(\.x) != points.map(\.x).sorted() {
            print("警告：点击的横坐标不是严格从左到右，请确认顺序是 A S D J K L。")
        }
        print("点击顺序：\(keys.joined(separator: " → "))")
        var entries: [[String: Any]] = []
        for (key, point) in zip(keys, points) {
            let x1920 = point.x * 1920
            let y1920 = point.y * 1920 * size.height / size.width
            print(String(format: "%@  normalized=(%.6f, %.6f)  reference1920=(%.1f, %.1f)",
                         key, point.x, point.y, x1920, y1920))
            entries.append(["key": key, "x": point.x, "y": point.y,
                            "x1920": x1920, "y1920": y1920])
        }
        let payload: [String: Any] = [
            "windowWidth": size.width,
            "windowHeight": size.height,
            "points": entries
        ]
        do {
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: URL(fileURLWithPath: "/tmp/betterfi-music-points.json"), options: .atomic)
            print("JSON 已写入 /tmp/betterfi-music-points.json")
        } catch {
            print("写入取点文件失败：\(error.localizedDescription)")
        }
        window?.close()
        NSApp.terminate(nil)
    }

    private func cancel() {
        print("已取消，未记录取点。")
        window?.close()
        NSApp.terminate(nil)
    }

    private func gameApplication() -> NSRunningApplication? {
        for identifier in ["com.miHoYo.Yuanshen", "com.miHoYo.GenshinImpact"] {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: identifier).first {
                return app
            }
        }
        return nil
    }

    /// 选择当前屏幕上尺寸最大、比例接近 Mac 窗口的游戏主窗口，排除小工具窗。
    private func gameWindowFrame(processID: pid_t) -> CGRect? {
        let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.compactMap { item -> CGRect? in
            guard item[kCGWindowOwnerPID as String] as? pid_t == processID,
                  item[kCGWindowLayer as String] as? Int == 0,
                  let bounds = item[kCGWindowBounds as String] as? [String: Any] else { return nil }
            let number: (String) -> CGFloat = { key in
                CGFloat((bounds[key] as? NSNumber)?.doubleValue ?? 0)
            }
            let frame = CGRect(x: number("X"), y: number("Y"),
                               width: number("Width"), height: number("Height"))
            let ratio = frame.width / frame.height
            guard frame.width >= 400, frame.height >= 250, (1.2...2.0).contains(ratio) else { return nil }
            return frame
        }.max { $0.width * $0.height < $1.width * $1.height }
    }
}

/// 让无边框取点层可以成为键盘焦点窗口，从而接收 Esc。
@MainActor
final class CalibrationWindow: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// 透明取点层：左键记录坐标，Esc 取消，六点后回调。
@MainActor
final class CalibrationView: NSView {
    private let keys: [String]
    private let selectBounds: Bool
    private let onFinish: ([CGPoint], CGSize) -> Void
    private let onCancel: () -> Void
    private var points: [CGPoint] = []
    private var topLeft: CGPoint?
    private var selectedBounds: CGRect?

    /// 当前取点使用的内容区域，手动模式下由用户点击两角确定。
    private var captureBounds: CGRect? { selectBounds ? selectedBounds : bounds }

    init(keys: [String], selectBounds: Bool, onFinish: @escaping ([CGPoint], CGSize) -> Void,
         onCancel: @escaping () -> Void) {
        self.keys = keys
        self.selectBounds = selectBounds
        self.onFinish = onFinish
        self.onCancel = onCancel
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.06).cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("不支持从 nib 创建")
    }

    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        guard let area = captureBounds else {
            if let topLeft, local.x - topLeft.x >= 100, topLeft.y - local.y >= 80 {
                selectedBounds = CGRect(x: topLeft.x, y: local.y, width: local.x - topLeft.x, height: topLeft.y - local.y)
            } else {
                topLeft = local
            }
            needsDisplay = true
            return
        }
        guard area.contains(local), points.count < keys.count else { return }
        let point = CGPoint(x: (local.x - area.minX) / area.width, y: (area.maxY - local.y) / area.height)
        points.append(point)
        needsDisplay = true
        if points.count == keys.count {
            onFinish(points, area.size)
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onCancel() }
        else { super.keyDown(with: event) }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        NSColor.systemOrange.setStroke()
        let border = NSBezierPath(rect: (captureBounds ?? bounds).insetBy(dx: 1, dy: 1))
        border.lineWidth = 2
        border.stroke()

        let banner = NSRect(x: 24, y: bounds.height - 74, width: bounds.width - 48, height: 48)
        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: banner, xRadius: 8, yRadius: 8).fill()
        let text: String
        if captureBounds == nil {
            text = topLeft == nil ? "点击游戏画面的左上角，排除标题栏和黑边。Esc 取消" : "点击游戏画面的右下角。Esc 取消"
        } else {
            let next = points.count < keys.count ? keys[points.count] : "完成"
            text = "下一个：\(next)    依次点击 A S D J K L 六个判定点，Esc 取消"
        }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 15, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        text.draw(in: banner.insetBy(dx: 14, dy: 13), withAttributes: attributes)

        guard let area = captureBounds else { return }
        for (index, point) in points.enumerated() {
            let center = CGPoint(x: area.minX + point.x * area.width, y: area.maxY - point.y * area.height)
            NSColor.systemYellow.withAlphaComponent(0.35).setFill()
            NSBezierPath(ovalIn: CGRect(x: center.x - 15, y: center.y - 15,
                                        width: 30, height: 30)).fill()
            NSColor.systemYellow.setStroke()
            let ring = NSBezierPath(ovalIn: CGRect(x: center.x - 15, y: center.y - 15,
                                                   width: 30, height: 30))
            ring.lineWidth = 2
            ring.stroke()
            let label = keys[index] as NSString
            label.draw(at: CGPoint(x: center.x + 18, y: center.y + 10), withAttributes: attributes)
        }
    }
}
