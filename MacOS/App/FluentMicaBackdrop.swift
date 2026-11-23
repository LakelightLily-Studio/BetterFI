import AppKit
import CoreImage
import ImageIO
import SwiftUI

/// 使用当前屏幕壁纸生成不透明底材，失焦或减少透明度时切回纯色。
struct FluentMicaBackdrop: NSViewRepresentable {
    let dark: Bool
    let solid: Bool

    func makeNSView(context: Context) -> BackdropView {
        BackdropView()
    }

    func updateNSView(_ view: BackdropView, context: Context) {
        view.configure(dark: dark, solid: solid)
    }

    final class BackdropView: NSView {
        private var dark = true
        private var solid = false
        private var wallpaperURL: URL?
        private var wallpaper: CGImage?
        private var sampleTask: Task<Void, Never>?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(dark: Bool, solid: Bool) {
            self.dark = dark
            self.solid = solid
            refreshWallpaper()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            let workspaceCenter = NSWorkspace.shared.notificationCenter
            workspaceCenter.removeObserver(self)

            if let window {
                for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didResignKeyNotification] {
                    center.addObserver(self, selector: #selector(updatePosition), name: name, object: window)
                }
                for name in [NSWindow.didChangeScreenNotification, NSWindow.didBecomeKeyNotification] {
                    center.addObserver(self, selector: #selector(refreshWallpaper), name: name, object: window)
                }
                workspaceCenter.addObserver(self, selector: #selector(refreshWallpaper),
                                            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
            }
            refreshWallpaper()
        }

        override func draw(_ dirtyRect: NSRect) {
            let base: CGFloat = dark ? 32.0 / 255 : 243.0 / 255
            NSColor(srgbRed: base, green: base, blue: base, alpha: 1).setFill()
            dirtyRect.fill()

            guard !solid, let wallpaper, let window, window.isKeyWindow, let screen = window.screen,
                  let graphics = NSGraphicsContext.current?.cgContext else { return }
            let desktop = convert(window.convertFromScreen(screen.frame), from: nil)
            let width = CGFloat(wallpaper.width)
            let height = CGFloat(wallpaper.height)
            let scale = max(desktop.width / width, desktop.height / height)
            let imageRect = CGRect(x: desktop.midX - width * scale / 2, y: desktop.midY - height * scale / 2,
                                   width: width * scale, height: height * scale)
            graphics.saveGState()
            graphics.clip(to: desktop)
            graphics.interpolationQuality = .high
            graphics.setAlpha(dark ? 0.17 : 0.23)
            graphics.draw(wallpaper, in: imageRect)
            graphics.restoreGState()
        }

        @objc private func updatePosition() {
            needsDisplay = true
        }

        @objc private func refreshWallpaper() {
            needsDisplay = true
            let url = solid ? nil : window?.screen.flatMap { NSWorkspace.shared.desktopImageURL(for: $0) }
            guard wallpaperURL != url else { return }
            sampleTask?.cancel()
            wallpaperURL = url
            wallpaper = nil
            guard let url, url.isFileURL else { return }

            sampleTask = Task { [weak self] in
                let image = await Task.detached(priority: .utility) { Self.blurredThumbnail(url) }.value
                guard !Task.isCancelled, let self, self.wallpaperURL == url else { return }
                self.wallpaper = image
                self.needsDisplay = true
            }
        }

        /// 缓存低分辨率模糊图。拖动窗口时只更新取样位置。
        nonisolated private static func blurredThumbnail(_ url: URL) -> CGImage? {
            let options = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 320
            ] as CFDictionary
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
            let input = CIImage(cgImage: image)
            let blurred = input.clampedToExtent().applyingGaussianBlur(sigma: 16).cropped(to: input.extent)
            return CIContext().createCGImage(blurred, from: input.extent)
        }
    }
}
