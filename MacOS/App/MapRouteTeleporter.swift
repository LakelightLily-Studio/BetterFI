import Carbon.HIToolbox
import CoreGraphics
import os

/// 根据大地图的识别坐标移动地图、选择传送点并核验落地位置。
@MainActor
final class MapRouteTeleporter {
    private static let logger = Logger(subsystem: "io.bettergi.mac.prototype", category: "MapRoute")
    private let game: MapGameSession
    private let worker: MapRecognitionWorker
    private let scene: MapRouteScene
    private let telemetry: FaritoneRouteTelemetry?
    private let reader = MapTextReader()

    init(game: MapGameSession, worker: MapRecognitionWorker, scene: MapRouteScene,
         telemetry: FaritoneRouteTelemetry? = nil) {
        self.game = game
        self.worker = worker
        self.scene = scene
        self.telemetry = telemetry
    }

    /// 关掉复苏确认后再开地图，传送成功后留时间让神像恢复角色。
    func recoverFight(near point: MapRoutePoint, dismissRevival: Bool) async throws {
        if dismissRevival {
            try await game.key(kVK_Escape)
            try await Task.sleep(for: .milliseconds(600))
        }
        _ = try await teleport(to: point, only: "Goddess")
        try await Task.sleep(for: .seconds(4))
    }

    /// 普通传送吸附到最近的标记；force_tp 使用路线给出的准确坐标。
    func teleport(to point: MapRoutePoint, only type: String? = nil, allowExistingArrival: Bool = false) async throws -> MapPlayerPosition {
        let catalog = try MapTeleportCatalog.load()
        guard let (sceneData, anchor) = catalog.nearest(to: point, on: scene, type: type) else {
            throw MapRouteError("该场景缺少可用的传送点。")
        }
        let force = type == nil && point.action == "force_tp"
        let target = MapRoutePoint(x: force ? point.x : anchor.x, y: force ? point.y : anchor.y)
        if allowExistingArrival, !force, type == nil, scene == .teyvat, let telemetry,
           let position = try await telemetry.existingLanding(at: anchor) {
            try game.prepareTelemetryRouteInput()
            Self.logger.notice("已核实「\(anchor.name, privacy: .public)」落点 (\(position.x), \(position.y)) 和高度，不重复开图。")
            return position
        }

        let area = MapTeleportLabels.aliases(for: scene == .teyvat ? [anchor.country] : [scene.title, sceneData.description])
        if let telemetry {
            guard scene == .teyvat else { throw FaritoneRouteTelemetry.Failure(message: "Faritone 传送仅支持提瓦特。") }
            try game.prepareTelemetryRouteInput()
            try await telemetry.selectTeleport(anchor, target: target, areas: area) { [game] in try game.checkRouteInput() }
            return try await waitForTelemetryArrival(near: target, anchor: anchor, telemetry: telemetry)
        }
        var (frame, ui) = try await openMap()
        var switchedCountry = area.isEmpty

        for attempt in 0..<4 {
            guard let ground = ui.ground else { break }
            do {
                try await game.clickMapControl(ground.location)
                try await Task.sleep(for: .milliseconds(420))
                frame = try await game.capture(wholeWindow: true)
                break
            } catch is MapGameSession.WindowMoved {
                guard attempt < 3 else { throw MapGameSession.WindowMoved() }
                (frame, ui) = try await openMap()
            }
        }

        let areaNames = MapTeleportLabels.aliases(for: Set(catalog.data.flatMap { $0.points.map(\.country) } +
            catalog.data.map(\.description) + MapRouteScene.allCases.map(\.title) + ["提瓦特", "当前位置", "尘歌壶"]).sorted())
        var selectedTarget = false
        for attempt in 0..<14 {
            try Task.checkCancellation()
            do {
                let bounds = try await worker.recognize(MapScreenBounds?.self, command: .mapBounds, image: frame)
                if let projected = bounds?.project(x: target.x, y: target.y) {
                    if (0.13...0.82).contains(projected.x) && (0.13...0.86).contains(projected.y) {
                        try await game.clickMapControl(projected)
                        Self.logger.notice("已点选「\(anchor.name, privacy: .public)」地图投影 (\(projected.x), \(projected.y))。")
                        selectedTarget = true
                        break
                    }
                    if !switchedCountry && max(abs(projected.x - 0.5), abs(projected.y - 0.5)) > 1.4 {
                        try await switchArea(area, available: areaNames)
                        switchedCountry = true
                    } else {
                        let dx = min(max(0.5 - projected.x, -0.34), 0.34)
                        let dy = min(max(0.5 - projected.y, -0.33), 0.33)
                        try await game.drag(from: CGPoint(x: 0.5, y: 0.5), to: CGPoint(x: 0.5 + dx, y: 0.5 + dy))
                    }
                } else if !switchedCountry {
                    try await switchArea(area, available: areaNames)
                    switchedCountry = true
                } else {
                    try game.zoom(attempt.isMultiple(of: 3) ? 2 : -1)
                }
            } catch is MapGameSession.WindowMoved {}
            try await Task.sleep(for: .milliseconds(330))
            frame = try await game.capture(wholeWindow: true)
        }
        guard selectedTarget else { throw MapRouteError("无法识别大地图上的传送点「\(anchor.name)」。") }

        try await Task.sleep(for: .milliseconds(300))
        var selectedCandidate = false
        var confirmed = false
        let candidateNames = MapTeleportLabels.aliases(for: anchor.type == "Goddess" ? [anchor.name, "七天神像"] : [anchor.name])
        for _ in 0..<10 {
            do {
                frame = try await game.capture(wholeWindow: true)
                ui = try await inspect(frame)
                if ui.isMapOpen {
                    if let button = try await MapTeleportLabels.confirmationPoint(in: frame, icon: ui.teleport, reader: reader) {
                        try await game.clickMapControl(button)
                        confirmed = true
                        break
                    }
                    if !selectedCandidate, ui.teleport == nil {
                        let entries = try await reader.labels(candidateNames, in: frame, region: MapTeleportLabels.candidates)
                        if let entry = MapTeleportLabels.best(entries) {
                            try await game.clickMapControl(entry.location)
                            selectedCandidate = true
                        }
                    }
                }
            } catch is MapGameSession.WindowMoved {}
            try await Task.sleep(for: .milliseconds(220))
        }
        guard confirmed else { throw MapRouteError("传送面板中未识别到「传送」按钮。") }
        // 确认按钮点击后，大地图会关闭。仍停留在传送面板时按未确认处理。
        for _ in 0..<8 {
            try await Task.sleep(for: .milliseconds(250))
            do {
                if try await !inspect(game.capture(wholeWindow: true)).isMapOpen {
                    return try await waitForArrival(near: target)
                }
            } catch is MapGameSession.WindowMoved {
                continue
            }
        }
        throw MapRouteError("点击「传送」后，大地图没有关闭。")
    }

    /// 读取大地图中心作为搜索初值。下一轮小地图匹配仍须确认玩家实际位置。
    func readLocationHint() async throws -> MapScreenBounds? {
        let (frame, _) = try await openMap()
        let bounds = try await worker.recognize(MapScreenBounds?.self, command: .mapBounds, image: frame)
        try await closeMap()
        return bounds
    }

    /// 两帧都只允许一个与小地图附近坐标一致的青色玩家标记。
    func readPlayerAnchor(near position: MapPlayerPosition) async throws -> (position: CGPoint, uncertainty: Double)? {
        let (frame, _) = try await openMap()
        let result: (position: CGPoint, uncertainty: Double)?
        do {
            result = try await stablePlayerAnchor(in: frame, near: position)
        } catch is MapGameSession.WindowMoved {
            // 尺寸持续变化时重新确认地图已关，再把定位交给路线循环。
            try await closeMap()
            return nil
        }
        try await closeMap()
        return result
    }

    private func stablePlayerAnchor(in frame: CGImage, near position: MapPlayerPosition) async throws
        -> (position: CGPoint, uncertainty: Double)? {
        let markers = try await worker.recognize([MapScreenPoint].self, command: .playerMapMarkers, image: frame)
        guard !markers.isEmpty,
              let bounds = try await worker.recognize(MapScreenBounds?.self, command: .mapBounds, image: frame) else { return nil }
        let unitsPerPixel = max((bounds.left - bounds.right) / Double(frame.width),
                                (bounds.top - bounds.bottom) / Double(frame.height))
        guard unitsPerPixel < 2 else { return nil }
        guard let first = uniqueMarker(markers, bounds: bounds, near: position) else { return nil }
        let next = try await game.capture(wholeWindow: true)
        guard next.width == frame.width, next.height == frame.height else { return nil }
        let repeated = try await worker.recognize([MapScreenPoint].self, command: .playerMapMarkers, image: next)
        guard let second = uniqueMarker(repeated, bounds: bounds, near: position),
              hypot(first.x - second.x, first.y - second.y) < 2.5 else { return nil }
        // 复核第二帧地形位置，避免地图在开场动画结束前仍在平移。
        guard let nextBounds = try await worker.recognize(MapScreenBounds?.self, command: .mapBounds, image: next),
              let confirmed = uniqueMarker(repeated, bounds: nextBounds, near: position),
              hypot(first.x - confirmed.x, first.y - confirmed.y) < 2.5 else { return nil }
        return (CGPoint(x: (first.x + confirmed.x) / 2, y: (first.y + confirmed.y) / 2), max(2.5, unitsPerPixel * 6))
    }

    private func uniqueMarker(_ markers: [MapScreenPoint], bounds: MapScreenBounds, near position: MapPlayerPosition) -> CGPoint? {
        let nearby = markers.map { bounds.position(at: $0.location) }.filter { hypot($0.x - position.x, $0.y - position.y) < 42 }
        return nearby.count == 1 ? nearby.first : nil
    }

    private func closeMap() async throws {
        // Esc 发给前台游戏，不依赖识别帧在屏幕上的位置。
        try await game.key(kVK_Escape)
        for _ in 0..<10 {
            try await Task.sleep(for: .milliseconds(200))
            if try await !inspect(game.capture(wholeWindow: true)).isMapOpen { return }
        }
        throw MapRouteError("大地图关闭后未恢复游戏画面。")
    }

    func returnToFieldIfMapOpen() async throws {
        if let telemetry {
            if try await telemetry.isMapPage() { _ = try await telemetry.closeMapIfSupported() }
            return
        }
        let frame = try await game.capture(wholeWindow: true)
        if try await inspect(frame).isMapOpen { try await closeMap() }
    }

    private func openMap() async throws -> (CGImage, MapTeleportInterface) {
        var pressedMap = false
        for _ in 0..<16 {
            do {
                let frame = try await game.capture(wholeWindow: true)
                let ui = try await inspect(frame)
                if ui.isMapOpen { return (frame, ui) }
                if !pressedMap {
                    try game.checkRouteInput()
                    try await game.key(kVK_ANSI_M)
                    pressedMap = true
                }
            } catch is MapGameSession.WindowMoved {
                // 台前调度与全屏过渡可能改变窗口尺寸，等下一帧重新识别。
            }
            try await Task.sleep(for: .milliseconds(220))
        }
        if !pressedMap { throw MapGameSession.WindowMoved() }
        throw MapRouteError("打开大地图失败。")
    }

    private func switchArea(_ names: [String], available: [String]) async throws {
        let title = names.first ?? scene.title
        var readyToReadMenu = false
        for _ in 0..<4 {
            do {
                let frame = try await game.capture(wholeWindow: true)
                let ui = try await inspect(frame)
                guard ui.isMapOpen else {
                    throw MapRouteError("切换地图区域前，大地图未处于打开状态。")
                }
                if let icon = ui.areaSelector {
                    guard ui.teleport == nil else { throw MapRouteError("请先关闭当前传送面板，再切换地图区域。") }
                    try await game.clickMapControl(icon.location)
                } else if ui.choose == nil {
                    let rows = try await reader.labels(available, in: frame, region: MapTeleportLabels.menu)
                    if !MapTeleportLabels.hasAreaMenu(rows) {
                        guard ui.teleport == nil else { throw MapRouteError("请先关闭当前传送面板，再切换地图区域。") }
                        let selectorNames = available + ["地图", "地圖", "地图区域", "地圖區域", "切换区域", "切換區域", "Map Region"]
                        let buttons = try await reader.labels(selectorNames, in: frame, region: MapTeleportLabels.selector, match: .word)
                        guard let button = buttons.max(by: { $0.location.y < $1.location.y }) else {
                            throw MapRouteError("已打开大地图，但未识别到右下角的区域入口。")
                        }
                        try await game.clickMapControl(button.location)
                    }
                }
                readyToReadMenu = true
                break
            } catch is MapGameSession.WindowMoved {
                try await Task.sleep(for: .milliseconds(100))
            }
        }
        guard readyToReadMenu else { throw MapGameSession.WindowMoved() }

        var sawAreaMenu = false
        for _ in 0..<10 {
            try await Task.sleep(for: .milliseconds(170))
            do {
                let frame = try await game.capture(wholeWindow: true)
                let ui = try await inspect(frame)
                let rows = try await reader.labels(available, in: frame, region: MapTeleportLabels.menu)
                guard ui.isMapOpen, ui.choose != nil || MapTeleportLabels.hasAreaMenu(rows) else { continue }
                sawAreaMenu = true
                guard let entry = MapTeleportLabels.best(rows.filter { names.contains($0.name) }) else { continue }
                try await game.clickMapControl(entry.location)
                try await waitForAreaMenuToClose(available, title: title)
                return
            } catch is MapGameSession.WindowMoved {
                continue
            }
        }
        guard sawAreaMenu else { throw MapRouteError("已点击右下角入口，但未识别到地图区域列表。") }
        throw MapRouteError("地图区域列表中找不到「\(title)」。")
    }

    private func waitForAreaMenuToClose(_ available: [String], title: String) async throws {
        var missing = 0
        for _ in 0..<8 {
            try await Task.sleep(for: .milliseconds(180))
            do {
                let frame = try await game.capture(wholeWindow: true)
                let ui = try await inspect(frame)
                if ui.isMapOpen, ui.areaSelector != nil, ui.choose == nil { return }
                let rows = try await reader.labels(available, in: frame, region: MapTeleportLabels.menu)
                if ui.choose != nil || MapTeleportLabels.hasAreaMenu(rows) { missing = 0 }
                else if ui.isMapOpen {
                    missing += 1
                    if missing >= 2 { return }
                }
            } catch is MapGameSession.WindowMoved {
                missing = 0
            }
        }
        throw MapRouteError("点击「\(title)」后，地图区域列表没有关闭。")
    }

    private func waitForArrival(near target: MapRoutePoint) async throws -> MapPlayerPosition {
        let deadline = ContinuousClock.now + .seconds(55)
        var previous: MapPlayerPosition?
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(480))
            let image = try await game.capture(wholeWindow: true, native: true)
            let frame = try game.standardRouteFrame(image)
            if try await inspect(frame).isMapOpen {
                previous = nil
                continue
            }
            // 传送锚点是可靠的附近坐标。从这里先做局部匹配，避免将类似地形误认成落点。
            try await worker.setRouteLocationHint(x: target.x, y: target.y)
            guard let position = try await worker.recognize(MapPlayerPosition?.self, command: .locateRouteCrop, image: image),
                  position.distance(to: target) <= 65 else {
                previous = nil
                continue
            }
            if let previous, hypot(position.x - previous.x, position.y - previous.y) <= 8 {
                return position
            }
            previous = position
        }
        throw MapRouteError("无法确认传送完成或落地位置偏离目标。")
    }

    private func waitForTelemetryArrival(near target: MapRoutePoint, anchor: MapTeleportCatalog.Destination,
                                         telemetry: FaritoneRouteTelemetry) async throws -> MapPlayerPosition {
        let startedAt = ContinuousClock.now
        let deadline = startedAt + .seconds(55)
        var previous: FaritoneRouteTelemetry.Observation?
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(200))
            guard game.isFocused else { throw MapGameSession.FocusLost() }
            guard let sample = try await telemetry.latest(), sample.sampledAt >= startedAt,
                  anchor.landing != nil ? anchor.matchesLanding(sample.position, altitude: sample.altitude) : sample.position.distance(to: target) <= 65 else {
                previous = nil
                continue
            }
            if let previous, sample.sequence > previous.sequence, sample.sampledAt > previous.sampledAt,
               sample.position.distance(to: previous.position) < 0.5, try await telemetry.isPlayableHUD() {
                return sample.position
            }
            previous = sample
        }
        throw FaritoneRouteTelemetry.Failure(message: "Faritone 未确认传送落点，请检查是否已回到提瓦特大世界。")
    }

    private func inspect(_ image: CGImage) async throws -> MapTeleportInterface {
        try await worker.recognize(MapTeleportInterface.self, command: .interface, image: image)
    }
}
