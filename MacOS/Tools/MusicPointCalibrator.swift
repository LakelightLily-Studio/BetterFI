#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

MainActor.assumeIsolated {
    if CommandLine.arguments.dropFirst().contains("--help") {
        print("进入千音雅集演奏界面后运行脚本，按 A → S → D → J → K → L 点击六个判定点。")
        print("按 Esc 取消。完成后坐标会写入 /tmp/bettergi-music-points.json。")
    } else {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = CalibratorDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

/// 管理游戏窗口定位、取点层和结果输出。
@MainActor
final class CalibratorDelegate: NSObject, NSApplicationDelegate {
    private let keys = ["A", "S", "D", "J", "K", "L"]
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let game = gameApplication(), let frame = gameWindowFrame(processID: game.processIdentifier) else {
            print("未找到原神主窗口。请先打开原神并进入千音雅集演奏界面。")
            NSApp.terminate(nil)
            return
        }

        game.activate(from: .current, options: [.activateAllWindows])
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(700))
            showCalibration(for: frame)
        }
    }

    /// 覆盖层只接收鼠标，点击位置按窗口内容归一化，不依赖 Retina 像素倍数。
    private func showCalibration(for frame: CGRect) {
        let screenHeight = NSScreen.screens.first?.frame.height ?? frame.maxY
        let content = NSRect(x: frame.minX, y: screenHeight - frame.maxY,
                             width: frame.width, height: frame.height)
        let overlay = CalibrationWindow(contentRect: content, styleMask: .borderless,
                                        backing: .buffered, defer: false)
        overlay.isReleasedWhenClosed = false
        overlay.isOpaque = false
        overlay.backgroundColor = .clear
        overlay.hasShadow = false
        overlay.level = .screenSaver
        overlay.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        overlay.ignoresMouseEvents = false

        let view = CalibrationView(keys: keys, onFinish: finish, onCancel: cancel)
        overlay.contentView = view
        overlay.makeKeyAndOrderFront(nil)
        overlay.makeFirstResponder(view)
        NSApp.activate(ignoringOtherApps: true)
        window = overlay
    }

    /// 输出正常坐标、1920 宽度参考坐标和 JSON，方便直接写死或复核。
    private func finish(_ points: [CGPoint]) {
        guard points.count == keys.count else { return }
        if points.map(\.x) != points.map(\.x).sorted() {
            print("警告：点击的横坐标不是严格从左到右，请确认顺序是 A S D J K L。")
        }
        print("点击顺序：\(keys.joined(separator: " → "))")
        var entries: [[String: Any]] = []
        for (key, point) in zip(keys, points) {
            let x1920 = point.x * 1920
            let y1920 = point.y * 1920 * (window.map { $0.frame.height / $0.frame.width } ?? 1)
            print(String(format: "%@  normalized=(%.6f, %.6f)  reference1920=(%.1f, %.1f)",
                         key, point.x, point.y, x1920, y1920))
            entries.append(["key": key, "x": point.x, "y": point.y,
                            "x1920": x1920, "y1920": y1920])
        }
        let payload: [String: Any] = [
            "windowWidth": window?.frame.width ?? 0,
            "windowHeight": window?.frame.height ?? 0,
            "points": entries
        ]
        if let data = try? JSONSerialization.data(withJSONObject: payload,
                                                  options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: "/tmp/bettergi-music-points.json"), options: .atomic)
            print("JSON 已写入 /tmp/bettergi-music-points.json")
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
            guard frame.width >= 800, frame.height >= 450, (1.2...2.0).contains(ratio) else { return nil }
            return frame
        }.max { $0.width * $0.height < $1.width * $1.height }
    }
}

/// 让无边框取点层可以成为键盘焦点窗口，从而接收 Esc。
@MainActor
final class CalibrationWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

/// 透明取点层：左键记录坐标，Esc 取消，六点后回调。
@MainActor
final class CalibrationView: NSView {
    private let keys: [String]
    private let onFinish: ([CGPoint]) -> Void
    private let onCancel: () -> Void
    private var points: [CGPoint] = []

    init(keys: [String], onFinish: @escaping ([CGPoint]) -> Void, onCancel: @escaping () -> Void) {
        self.keys = keys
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

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        guard bounds.width > 0, bounds.height > 0 else { return }
        let point = CGPoint(x: local.x / bounds.width, y: 1 - local.y / bounds.height)
        points.append(point)
        needsDisplay = true
        if points.count == keys.count {
            onFinish(points)
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onCancel() }
        else { super.keyDown(with: event) }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        NSColor.systemOrange.setStroke()
        let border = NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1))
        border.lineWidth = 2
        border.stroke()

        let banner = NSRect(x: 24, y: bounds.height - 74, width: bounds.width - 48, height: 48)
        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: banner, xRadius: 8, yRadius: 8).fill()
        let next = points.count < keys.count ? "下一个：\(keys[points.count])" : "完成"
        let text = "\(next)    依次点击 A S D J K L 六个判定点，Esc 取消"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 15, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        text.draw(in: banner.insetBy(dx: 14, dy: 13), withAttributes: attributes)

        for (index, point) in points.enumerated() {
            let center = CGPoint(x: point.x * bounds.width,
                                 y: (1 - point.y) * bounds.height)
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
