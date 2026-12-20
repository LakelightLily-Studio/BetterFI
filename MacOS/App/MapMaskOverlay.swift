import AppKit
import SwiftUI

/// 透明浮窗跟随独立游戏窗口。小地图和普通鼠标操作始终穿透。
@MainActor
final class MapMaskOverlay {
    /// 覆盖跟踪中偶发丢帧和下一次识别的时间，同时限制旧点位在移动中的保留时间。
    private static let movingMiniMapLifetime: Duration = .milliseconds(350)
    private let model: MapMaskModel
    private let canvas = MapMaskCanvas()
    private var panel: NSPanel?
    private var detailPanel: NSPanel?
    private var detailPointID: Int?
    private var monitor: Task<Void, Never>?
    private var lastDetailAnchor: CGPoint?
    private var targetBounds: CGRect?
    private var visibleUntil: ContinuousClock.Instant?
    private var isCurrentCapture: (@MainActor () -> Bool)?

    init(model: MapMaskModel) {
        self.model = model
        canvas.onMarker = { [weak self] id, hide, location in
            guard let self else { return }
            if hide {
                model.hide(id)
                canvas.markers.removeAll { $0.id == id }
                if detailPointID == id { closeDetail() }
            } else {
                showDetail(id: id, location: location)
            }
        }
    }

    /// 直接将插件返回的视口投影到原神窗口，无有效投影时清除上一帧点位。
    func renderNative(_ view: MapMaskProjection.NativeView?, app: NSRunningApplication, windowID: CGWindowID,
                      size: CGSize, isCurrent: @escaping @MainActor () -> Bool) {
        guard isCurrent(), let window = PlayCoverGame.windowBounds(windowID, processID: app.processIdentifier),
              window.size == size else { hide(); return }
        switch view {
        case .big(let bounds):
            render(area: MapMaskProjection.fullArea, isMiniMap: false, app: app, windowID: windowID,
                   windowBounds: window, isCurrent: isCurrent, project: bounds.project)
        case .mini(let mini) where model.miniMapEnabled:
            render(area: mini.area.inContent(MapMaskProjection.fullArea), isMiniMap: true,
                   app: app, windowID: windowID, windowBounds: window,
                   isCurrent: isCurrent, project: mini.project)
        default:
            hide()
        }
    }

    @discardableResult
    func render(area: CGRect, isMiniMap: Bool, app: NSRunningApplication, windowID: CGWindowID, windowBounds: CGRect,
                stableFrame: Bool = false, isCurrent: @escaping @MainActor () -> Bool,
                project: (Double, Double) -> CGPoint?) -> Int {
        guard model.enabled, PlayCoverGame.isForeground(app),
              let screenTop = NSScreen.screens.first?.frame.maxY else { hide(); return 0 }
        let windowFrame = CGRect(x: windowBounds.minX, y: screenTop - windowBounds.maxY,
                                 width: windowBounds.width, height: windowBounds.height)
        let drawingArea = CGRect(x: area.minX * windowFrame.width, y: area.minY * windowFrame.height,
                                 width: area.width * windowFrame.width, height: area.height * windowFrame.height)
        let waypointSize: CGFloat = isMiniMap ? 12 : 24
        let palette: [NSColor] = [.systemTeal, .systemOrange, .systemPurple, .systemBlue, .systemGreen, .systemPink]
        var cells = Set<Int>()
        var markers: [MapMaskCanvas.Marker] = []
        let columns = Int(windowFrame.width / waypointSize) + 2
        for point in model.points where !model.hidden.contains(point.id) {
            let correction = model.waypointCorrections[point.id]
            guard let location = MapMaskProjection.location(project(correction?.x ?? point.x, correction?.y ?? point.y), in: drawingArea,
                                                             circle: isMiniMap) else { continue }
            let waypoint = point.labelId == MapMaskAPI.Point.waypointLabelID
            if waypoint {
                let cell = Int(location.y / waypointSize) * columns + Int(location.x / waypointSize)
                guard cells.insert(cell).inserted else { continue }
            }
            // 采集物可能密集分布，保留每个中心，小地图用更小的圆点露出相邻位置。
            let size: CGFloat = waypoint ? waypointSize : (isMiniMap ? 5 : 12)
            let icon = waypoint || !isMiniMap ? model.icons[point.labelId] : nil
            let color = palette[abs(point.labelId % palette.count)]
            markers.append(.init(id: point.id, location: location, size: size, icon: icon, tint: color))
        }
        guard !markers.isEmpty else { hide(); return 0 }

        if let detailPointID {
            let next = markers.first { $0.id == detailPointID }?.location
            let shifted = lastDetailAnchor.flatMap { last in
                next.map { hypot($0.x - last.x, $0.y - last.y) > 10 }
            } ?? false
            if isMiniMap || targetBounds != windowBounds || next == nil || shifted {
                closeDetail()
            }
        }
        let window = panel ?? makeOverlay()
        if window.frame != windowFrame { window.setFrame(windowFrame, display: false) }
        targetBounds = windowBounds
        isCurrentCapture = isCurrent
        canvas.isMiniMap = isMiniMap
        canvas.miniMapArea = isMiniMap ? drawingArea : nil
        canvas.markers = markers
        let lifetime: Duration = switch (isMiniMap, stableFrame) {
        case (true, true): .milliseconds(400)
        case (true, false): Self.movingMiniMapLifetime
        case (false, _): .milliseconds(800)
        }
        visibleUntil = .now + lifetime
        if !window.isVisible { window.orderFrontRegardless() }
        startMonitor(app: app, windowID: windowID)
        updateMouseState()
        return markers.count
    }

    func hide() {
        guard monitor != nil || panel?.isVisible == true else { return }
        monitor?.cancel()
        monitor = nil
        closeDetail()
        panel?.orderOut(nil)
        panel?.ignoresMouseEvents = true
        canvas.markers = []
        targetBounds = nil
        visibleUntil = nil
        isCurrentCapture = nil
    }

    /// 画面开始变化后，静止帧的定位只保留到下一次正常更新窗口。
    func noteNewFrame() {
        guard canvas.isMiniMap, let visibleUntil else { return }
        self.visibleUntil = min(visibleUntil, .now + Self.movingMiniMapLifetime)
    }

    /// 小地图短暂失去匹配时沿用上一帧，超过有效期由监视器收起。
    func missedRecognition() {
        if !canvas.isMiniMap { hide() }
    }

    private func makeOverlay() -> NSPanel {
        let window = makePanel()
        window.contentView = canvas
        window.ignoresMouseEvents = true
        panel = window
        return window
    }

    private func makePanel() -> NSPanel {
        let window = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: true)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.isMovable = false
        window.animationBehavior = .none
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        return window
    }

    private func startMonitor(app: NSRunningApplication, windowID: CGWindowID) {
        guard monitor == nil else { return }
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, model.enabled, !canvas.isMiniMap || model.miniMapEnabled,
                      let visibleUntil, ContinuousClock.now < visibleUntil,
                      isCurrentCapture?() == true,
                      PlayCoverGame.isForeground(app),
                      PlayCoverGame.windowBounds(windowID, processID: app.processIdentifier) == targetBounds else {
                    self?.hide()
                    return
                }
                updateMouseState()
                do { try await Task.sleep(for: .milliseconds(45)) }
                catch { return }
            }
        }
    }

    private func updateMouseState() {
        guard let panel, panel.isVisible, !canvas.isMiniMap,
              NSEvent.modifierFlags.contains(.option) else {
            panel?.ignoresMouseEvents = true
            return
        }
        let cursor = panel.convertPoint(fromScreen: NSEvent.mouseLocation)
        panel.ignoresMouseEvents = canvas.marker(at: canvas.convert(cursor, from: nil)) == nil
    }

    private func showDetail(id: Int, location: CGPoint) {
        if detailPointID == id { closeDetail(); return }
        guard let panel, let point = model.points.first(where: { $0.id == id }) else { return }
        closeDetail()
        let window = makePanel()
        window.level = .popUpMenu
        window.hasShadow = true
        let size = CGSize(width: min(320, panel.frame.width), height: min(280, panel.frame.height))
        let base = panel.frame
        let frame = CGRect(x: min(max(base.minX + location.x + 16, base.minX), base.maxX - size.width),
                           y: min(max(base.maxY - location.y - size.height / 2, base.minY), base.maxY - size.height),
                           width: size.width, height: size.height)
        window.contentView = NSHostingView(rootView: MapMaskPointDetailView(
            model: model, id: id, name: model.labels[point.labelId]?.name ?? "地图点位",
            close: { [weak self] in self?.closeDetail() }
        ))
        window.setFrame(frame, display: false)
        detailPointID = id
        lastDetailAnchor = location
        detailPanel = window
        window.orderFrontRegardless()
    }

    private func closeDetail() {
        detailPanel?.orderOut(nil)
        detailPanel = nil
        detailPointID = nil
        lastDetailAnchor = nil
    }
}
