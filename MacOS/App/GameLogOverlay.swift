import AppKit

/// 沿用 BetterGI 日志区域的窗口比例，绘制近期任务消息并透传鼠标。
@MainActor
final class GameLogOverlay {
    private struct Entry {
        let time: String
        let message: String
    }

    private var entries: [Entry] = []
    private var panel: NSPanel?
    private var text: NSTextView?
    private var target: (app: NSRunningApplication, id: CGWindowID)?
    private var monitor: Task<Void, Never>?
    private var lastFontSize: CGFloat = 0
    private var dirty = true

    func append(_ message: String) {
        guard !message.isEmpty, entries.last?.message != message else { return }
        entries.append(Entry(time: Date.now.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits)),
                             message: message))
        if entries.count > 120 { entries.removeFirst(entries.count - 120) }
        dirty = true
        refresh()
    }

    func attach(to app: NSRunningApplication, windowID: CGWindowID) {
        if target?.app.processIdentifier != app.processIdentifier { entries.removeAll() }
        target = (app, windowID)
        dirty = true
        refresh()
        guard monitor == nil else { return }
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                self?.refresh()
                do { try await Task.sleep(for: .milliseconds(150)) }
                catch { return }
                if self == nil { return }
            }
        }
    }

    func detach() {
        monitor?.cancel()
        monitor = nil
        target = nil
        panel?.orderOut(nil)
    }

    private func refresh() {
        guard let target else { return }
        if target.app.isTerminated { detach(); return }
        guard !entries.isEmpty, PlayCoverGame.isForeground(target.app),
              let bounds = PlayCoverGame.windowBounds(target.id, processID: target.app.processIdentifier),
              bounds.width >= 300, bounds.height >= 200, let screenTop = NSScreen.screens.first?.frame.maxY else {
            if panel?.isVisible == true { panel?.orderOut(nil) }
            return
        }
        let width = max(240, bounds.width * (480.0 / 1920))
        let height = max(80, bounds.height * (188.0 / 1080))
        let frame = CGRect(x: bounds.minX + bounds.width * (20.0 / 1920),
                           y: screenTop - bounds.minY - bounds.height * (822.0 / 1080) - height,
                           width: width, height: height)
        let panel = panel ?? makePanel()
        let resized = panel.frame.size != frame.size
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        let size = max(9, 12 * bounds.height / 1080)
        if let text, dirty || resized || lastFontSize != size {
            let shadow = NSShadow()
            shadow.shadowBlurRadius = 4
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.75)
            shadow.shadowOffset = .zero
            text.textStorage?.setAttributedString(NSAttributedString(
                string: entries.map { "[\($0.time) INF] \($0.message)" }.joined(separator: "\n"),
                attributes: [.font: NSFont.monospacedSystemFont(ofSize: size, weight: .regular),
                             .foregroundColor: NSColor.lightGray, .shadow: shadow]))
            text.scrollToEndOfDocument(nil)
            lastFontSize = size
            dirty = false
        }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func makePanel() -> NSPanel {
        let window = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        let view = NSTextView(frame: .zero)
        view.isEditable = false
        view.isSelectable = false
        view.drawsBackground = false
        view.isVerticallyResizable = true
        view.autoresizingMask = .width
        view.textContainer?.widthTracksTextView = true
        view.textContainerInset = NSSize(width: 0, height: 5)
        scroll.documentView = view
        window.contentView = scroll
        panel = window
        text = view
        return window
    }
}
