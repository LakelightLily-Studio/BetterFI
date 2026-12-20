import AppKit
import Carbon.HIToolbox
import CoreGraphics
@preconcurrency import ScreenCaptureKit
import os

/// 只对本次用户启动的原神前台窗口截图并发送路线操作。
@MainActor
final class MapGameSession {
    private static let logger = Logger(subsystem: "io.bettergi.mac.prototype", category: "MapRoute")

    /// 截图跨越窗口移动或全屏动画时，丢弃这帧及其点击位置。
    struct WindowMoved: LocalizedError {
        var errorDescription: String? { "游戏窗口在截图时发生了移动。" }
    }

    struct FocusLost: LocalizedError {
        var errorDescription: String? { "原神已失焦，地图追踪已停止。" }
    }

    private let app: NSRunningApplication
    private let source: PlayCoverGame.WindowSource?
    private let configuration: SCStreamConfiguration
    private let windowID: CGWindowID
    private var lastWindowBounds: CGRect?
    private var contentBounds = CGRect(x: 0, y: 0, width: 1, height: 1)
    private var routeStreamRunning = false
    private var routeFrame: (sample: PickFrameStream.Frame, isCurrent: @MainActor () -> Bool)?
    private var routeCaptureSize: CGSize?
    private var refreshedCapture: (size: CGSize, source: PlayCoverGame.WindowSource)?

    var isFocused: Bool { PlayCoverGame.isForeground(app) }
    var processIdentifier: pid_t { app.processIdentifier }
    var targetWindowID: CGWindowID { windowID }
    private(set) var nativeAvatars = false

    /// 原生路线只需要窗口身份和尺寸。只枚举当前进程的可见主窗口，不创建捕获过滤器。
    static func routeWindow(pid: pid_t, selected: CGWindowID?) -> (id: CGWindowID, size: CGSize)? {
        let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.compactMap { info -> (id: CGWindowID, size: CGSize)? in
            guard info[kCGWindowOwnerPID as String] as? pid_t == pid, info[kCGWindowLayer as String] as? Int == 0,
                  let id = info[kCGWindowNumber as String] as? CGWindowID, selected == nil || id == selected,
                  let raw = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: raw as CFDictionary), !bounds.isEmpty,
                  selected != nil || (1.25...3.6).contains(bounds.width / bounds.height) else { return nil }
            return (id, bounds.size)
        }.max { $0.size.width * $0.size.height < $1.size.width * $1.size.height }
    }

    static func prepareRoute(app: NSRunningApplication, windowID: CGWindowID?, nativeAvatars: Bool) async throws -> MapGameSession {
        let deadline = ContinuousClock.now + .seconds(5)
        let pid = app.processIdentifier
        var readiness = MapCaptureContent.RouteWindowReadiness()
        var attempts = 0
        while .now < deadline {
            try Task.checkCancellation()
            guard PlayCoverGame.isForeground(app) else { throw FocusLost() }
            attempts += 1
            do {
                if nativeAvatars {
                    if let window = routeWindow(pid: pid, selected: windowID) {
                        if readiness.observe(id: window.id, size: window.size, pixels: window.size) {
                            logger.notice("Faritone 路线窗口已稳定，PID \(pid)，窗口 \(window.id)。")
                            return MapGameSession(app: app, nativeWindow: window.id)
                        }
                    } else { readiness = .init() }
                } else if let source = try await PlayCoverGame.findWindow(processID: pid, windowID: windowID) {
                    try Task.checkCancellation()
                    guard PlayCoverGame.isForeground(app) else { throw FocusLost() }
                    let size = PlayCoverGame.windowSize(source.windowID, processID: pid)
                    let pixels = CGSize(width: source.width, height: source.height)
                    if readiness.observe(id: source.windowID, size: size, pixels: pixels) {
                        logger.notice("路线窗口已稳定：PID \(pid)，窗口 \(source.windowID)，\(source.width) × \(source.height)，第 \(attempts) 次检查。")
                        return MapGameSession(app: app, source: source)
                    }
                } else {
                    readiness = .init()
                    if attempts == 1 { logger.notice("切到前台后暂未找到路线窗口，等待窗口恢复。") }
                }
            } catch let error as SCStreamError where PlayCoverGame.isTransientCaptureError(error) {
                readiness = .init()
            }
            try await Task.sleep(for: .milliseconds(120))
        }
        throw MapRouteError("原神已切到前台，但 5 秒内未找到稳定的游戏窗口。请还原原神窗口；若手动选过窗口，请重新选择。")
    }

    /// 原版方案钓鱼需要画面。等切换桌面和全屏动画结束后才接受第一帧。
    static func prepareFishing(app: NSRunningApplication, windowID: CGWindowID?) async throws -> MapGameSession {
        let deadline = ContinuousClock.now + .seconds(5)
        let pid = app.processIdentifier
        var readiness = MapCaptureContent.RouteWindowReadiness()
        var previousBounds: CGRect?
        while .now < deadline {
            try Task.checkCancellation()
            guard PlayCoverGame.isForeground(app) else { throw FocusLost() }
            do {
                if let source = try await PlayCoverGame.findWindow(processID: pid, windowID: windowID),
                   let bounds = PlayCoverGame.windowBounds(source.windowID, processID: pid) {
                    let pixels = CGSize(width: source.width, height: source.height)
                    if readiness.observe(id: source.windowID, size: bounds.size, pixels: pixels),
                       previousBounds == bounds {
                        let game = MapGameSession(app: app, source: source)
                        // 用实际截图复查窗口位置。重试期间没有提交任何输入。
                        _ = try await game.capture()
                        if game.lastWindowBounds == bounds { return game }
                    }
                    previousBounds = bounds
                } else {
                    previousBounds = nil
                }
            } catch is WindowMoved {
                previousBounds = nil
            } catch is PlayCoverGame.CaptureUnavailable {
                previousBounds = nil
            } catch let error as SCStreamError where PlayCoverGame.isTransientCaptureError(error) {
                previousBounds = nil
            }
            try await Task.sleep(for: .milliseconds(150))
        }
        throw MapRouteError("5 秒内未取得稳定的原神画面，请等窗口切换完成再启动钓鱼。")
    }

    /// 仅绑定应用和原生窗口，不持有 ScreenCaptureKit 截图源。
    init(app: NSRunningApplication, nativeWindow: CGWindowID) {
        self.app = app
        windowID = nativeWindow
        source = nil
        configuration = SCStreamConfiguration()
        nativeAvatars = true
    }

    convenience init(app: NSRunningApplication, windowID: CGWindowID? = nil) async throws {
        guard let window = try await PlayCoverGame.findWindow(processID: app.processIdentifier, windowID: windowID) else {
            throw PlayCoverGame.CaptureUnavailable()
        }
        self.init(app: app, source: window)
    }

    func withAvatarClient<Result>(_ action: @MainActor (FaritoneRouteTelemetry) async throws -> Result) async throws -> Result {
        guard let result = try await withFaritone(["avatar.state"], action: action) else {
            throw FaritoneRouteTelemetry.Failure(message: "Faritone 缺少角色状态能力。")
        }
        return result
    }

    func withFaritone<Result>(_ methods: Set<String>,
                              action: @MainActor (FaritoneRouteTelemetry) async throws -> Result) async throws -> Result? {
        guard nativeAvatars else { return nil }
        try checkForeground()
        let client = FaritoneRouteTelemetry()
        guard try await client.connectControl(expectedPID: processIdentifier, requiring: methods) else { return nil }
        do {
            try checkForeground()
            let result = try await action(client)
            await client.close()
            try checkForeground()
            return result
        } catch {
            await client.close()
            throw error
        }
    }

    /// 使用调用方已验证的窗口，避免全屏过场中按旧 ID 再查一次。
    init(app: NSRunningApplication, source window: PlayCoverGame.WindowSource) {
        self.app = app
        source = window
        self.windowID = window.windowID
        let scale = min(1920 / window.width, 1)
        let config = SCStreamConfiguration()
        config.width = Int((window.width * scale).rounded())
        config.height = Int((window.height * scale).rounded())
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.ignoreGlobalClipSingleWindow = true
        config.pixelFormat = kCVPixelFormatType_32BGRA
        configuration = config
    }

    /// 同一条路线的定位、拾取和传送共用窗口流，结束后等待流停止再恢复实时触发。
    func withRouteCapture(_ operation: @MainActor () async throws -> Void) async throws {
        guard !nativeAvatars, let source else { throw MapRouteError("Faritone 路线无法启动识图任务，请切换原版方案。") }
        try checkForeground()
        let bounds = try windowBounds()
        routeCaptureSize = bounds.size
        defer {
            routeCaptureSize = nil
            refreshedCapture = nil
        }
        routeStreamRunning = true
        let stream = Task {
            defer {
                routeFrame = nil
                routeStreamRunning = false
            }
            try? await PickFrameStream.run(source: source, isCurrent: {
                !Task.isCancelled && PlayCoverGame.isForeground(self.app)
            }, sourceIsCurrent: {
                (try? self.windowBounds().size) == bounds.size
            }, framesPerSecond: 30, capturesFullWindow: true) { sample, isCurrent in
                self.routeFrame = (sample, isCurrent)
            }
        }
        do {
            try await operation()
        } catch {
            stream.cancel()
            await stream.value
            throw error
        }
        stream.cancel()
        await stream.value
    }

    /// 捕获已选择的窗口。识别和点击共用这次捕获的坐标基准。
    func capture(wholeWindow: Bool = false, native: Bool = false) async throws -> CGImage {
        guard !nativeAvatars, source != nil else { throw FaritoneRouteTelemetry.Failure(message: "该路线动作尚需识图，请切换原版方案。") }
        guard routeCaptureSize != nil else {
            return try await captureFrame(wholeWindow: wholeWindow, native: native, inRoute: false)
        }
        for _ in 0..<3 {
            do {
                return try await captureFrame(wholeWindow: wholeWindow, native: native, inRoute: true)
            } catch is WindowMoved {
                try await Task.sleep(for: .milliseconds(80))
            }
        }
        throw WindowMoved()
    }

    private func captureFrame(wholeWindow: Bool, native: Bool, inRoute: Bool) async throws -> CGImage {
        try checkForeground()
        lastWindowBounds = nil
        let bounds = try windowBounds()
        let requestedAt = ContinuousClock.now
        var image: CGImage?
        var reportedContent: CGRect?
        while routeStreamRunning && bounds.size == routeCaptureSize && ContinuousClock.now - requestedAt < .milliseconds(280) {
            if let (sample, isCurrent) = routeFrame, sample.displayedAt >= requestedAt, isCurrent() {
                image = sample.windowImage
                reportedContent = sample.surfaceContent
                break
            }
            try await Task.sleep(for: .milliseconds(12))
        }
        let captured: CGImage
        if let image { captured = image }
        else { captured = try await captureSnapshot(native: native, windowSize: bounds.size) }
        try checkForeground()
        let current = try windowBounds()
        guard MapCaptureContent.matchesWindow(bounds, current, forScreenPosition: !inRoute) else {
            if wholeWindow {
                Self.logger.notice("整窗截图期间窗口边界变化：\(String(describing: bounds), privacy: .public) → \(String(describing: current), privacy: .public)。")
            }
            throw WindowMoved()
        }
        let useWindowSurface = wholeWindow || image != nil
        let content = useWindowSurface
            ? MapCaptureContent.cropWindowSurface(captured, reportedContent: reportedContent, windowSize: bounds.size)
            : MapCaptureContent.crop(captured)
        lastWindowBounds = current
        // 完整窗口流去掉的是缓冲区留边，剩下的游戏表面仍对应整个窗口。
        contentBounds = useWindowSurface ? CGRect(x: 0, y: 0, width: 1, height: 1) : content.rectangle
        return native ? content.image : try standardRouteFrame(content.image)
    }

    /// 其他 HUD 识别仍使用现有尺寸，路线小地图从同一帧的原始像素裁剪。
    func standardRouteFrame(_ image: CGImage) throws -> CGImage {
        let scale = min(1, 1920 / Double(image.width))
        guard scale < 1 else { return image }
        let width = Int((Double(image.width) * scale).rounded())
        let height = Int((Double(image.height) * scale).rounded())
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw MapRouteError("无法调整路线识别画面的尺寸。")
        }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let scaled = context.makeImage() else { throw MapRouteError("无法生成路线识别画面。") }
        return scaled
    }

    private func captureSnapshot(native: Bool, windowSize: CGSize) async throws -> CGImage {
        guard let source else { throw PlayCoverGame.CaptureUnavailable() }
        var snapshotSource = source
        if let routeCaptureSize, windowSize != routeCaptureSize {
            if let refreshedCapture, refreshedCapture.size == windowSize {
                snapshotSource = refreshedCapture.source
            } else {
                guard let updated = try await PlayCoverGame.findWindow(processID: app.processIdentifier, windowID: windowID) else {
                    throw PlayCoverGame.CaptureUnavailable()
                }
                refreshedCapture = (windowSize, updated)
                snapshotSource = updated
            }
        }
        let needsConfiguration = native || snapshotSource.width != source.width || snapshotSource.height != source.height
        let config = needsConfiguration ? SCStreamConfiguration() : configuration
        if needsConfiguration {
            let scale = native ? 1 : min(1, 1920 / snapshotSource.width)
            config.width = Int((snapshotSource.width * scale).rounded())
            config.height = Int((snapshotSource.height * scale).rounded())
            config.showsCursor = false
            config.ignoreShadowsSingleWindow = true
            config.ignoreGlobalClipSingleWindow = true
            config.pixelFormat = kCVPixelFormatType_32BGRA
        }
        for attempt in 0..<3 {
            try checkForeground()
            do {
                return try await SCScreenshotManager.captureImage(contentFilter: snapshotSource.filter, configuration: config)
            } catch let error as SCStreamError where PlayCoverGame.isTransientCaptureError(error)
                || error.code == .internalError || error.code == .failedToStart {
                guard attempt < 2 else { throw PlayCoverGame.CaptureUnavailable() }
                try await Task.sleep(for: .milliseconds(120))
            }
        }
        throw PlayCoverGame.CaptureUnavailable()
    }

    /// 保持游戏按键一段时间，取消、失焦、异常时也立即释放。
    func key(_ code: Int, _ duration: Duration = .milliseconds(90)) async throws {
        try await keys([code], duration)
    }

    /// 按住纳西妲战技并转动一周，最后释放键盘事件。
    func holdSkillAndSweep() async throws {
        try await withKeys([kVK_ANSI_E]) {
            try await Task.sleep(for: .milliseconds(370))
            for _ in 0..<24 {
                try rotate(dx: 46)
                try await Task.sleep(for: .milliseconds(32))
            }
        }
    }

    /// 按顺序按下组合键，按相反顺序释放。
    func keys(_ codes: [Int], _ duration: Duration) async throws {
        try await withKeys(codes) {
            try await waitWhileFocused(for: duration)
        }
    }

    /// 保持前进，叠加原版跳跃或冲刺键。两种输入均在取消或失焦时释放。
    func moveForward(for duration: Duration, jump: Bool = false, sprint: Duration? = nil) async throws {
        try checkRouteInput()
        try await withKeys([kVK_ANSI_W]) {
            let deadline = ContinuousClock.now + duration
            if jump { try await key(kVK_Space) }
            if let sprint {
                try await pressMouse(at: combatPointer(), button: .right,
                                     down: .rightMouseDown, up: .rightMouseUp, hold: sprint)
            }
            try await waitWhileFocused(for: max(.zero, deadline - ContinuousClock.now))
        }
    }

    func recenterCamera() async throws {
        try checkCombatInput()
        try await pressMouse(at: combatPointer(), button: .center,
                             down: .otherMouseDown, up: .otherMouseUp, hold: .milliseconds(65))
    }

    private func withKeys(_ codes: [Int], _ perform: @MainActor () async throws -> Void) async throws {
        try checkForeground()
        let events = try codes.map { try keyEvents($0) }
        for (down, _) in events { down.post(tap: .cghidEventTap) }
        defer { for (_, up) in events.reversed() { release(up) } }
        try await perform()
    }

    private func keyEvents(_ code: Int, modifierEvent: Bool = false) throws -> (CGEvent, CGEvent) {
        guard CGPreflightPostEventAccess(), let source = CGEventSource(stateID: .combinedSessionState) else {
            throw MapRouteError("缺少辅助功能授权，无法发送路线操作。")
        }
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: false) else {
            throw MapRouteError("系统无法创建游戏按键。")
        }
        if modifierEvent {
            down.type = .flagsChanged
            up.type = .flagsChanged
            down.flags = .maskShift
        } else {
            down.flags = []
        }
        up.flags = []
        down.setIntegerValueField(.eventSourceUserData, value: PlayCoverGame.syntheticInputTag)
        up.setIntegerValueField(.eventSourceUserData, value: PlayCoverGame.syntheticInputTag)
        return (down, up)
    }

    /// PC 原生疾跑绑定。鼠标锁定时优先使用游戏窗口中的现有位置。
    func beginRouteSprint(keyboard: Bool) throws -> CGEvent {
        let bounds = try routeInputBounds()
        if keyboard {
            let (down, up) = try keyEvents(kVK_Shift, modifierEvent: true)
            down.post(tap: .cghidEventTap)
            return up
        }
        let cursor = try? combatPointer()
        let point = cursor ?? CGPoint(x: bounds.midX, y: bounds.midY)
        return try postCombatInput(.mouse(1), at: point)
    }

    /// 通过相对鼠标事件水平转动游戏镜头。
    func rotate(dx: Int, dy: Int = 0) throws {
        try checkForeground()
        guard CGPreflightPostEventAccess(), let pointer = CGEvent(source: nil)?.location,
              let event = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: pointer, mouseButton: .left) else {
            throw MapRouteError("无法发送相对鼠标移动。")
        }
        event.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx))
        event.setIntegerValueField(.mouseEventDeltaY, value: Int64(dy))
        event.setIntegerValueField(.eventSourceUserData, value: PlayCoverGame.syntheticInputTag)
        event.post(tap: .cghidEventTap)
    }

    /// 两种方案都检查取消、前台和原窗口归属。只有识图输入依赖截图时的窗口位置。
    func checkCombatInput() throws {
        try checkForeground()
        try Self.validateCombatWindow(try windowBounds(), captured: lastWindowBounds, native: nativeAvatars)
    }

    /// 原生动作由游戏进程执行，台前调度缩放和窗口平移不影响动作坐标。
    static func validateCombatWindow(_ current: CGRect, captured: CGRect?, native: Bool) throws {
        guard native || captured == current else { throw WindowMoved() }
    }

    /// 路线按键和相对鼠标输入只需要同一目标窗口和可复用的画面尺寸。
    func checkRouteInput() throws { _ = try routeInputBounds() }

    /// 进程内定位与截图无关，仍须为本轮输入确认游戏窗口和焦点。
    func prepareTelemetryRouteInput() throws {
        try checkForeground()
        lastWindowBounds = try windowBounds()
    }

    private func routeInputBounds() throws -> CGRect {
        try checkForeground()
        let bounds = try windowBounds()
        // Faritone 路线全程进程内 RPC，输入不映射屏幕坐标，窗口尺寸变化（如台前调度缩略图）不影响注入。
        if nativeAvatars { return bounds }
        guard let lastWindowBounds,
              MapCaptureContent.matchesWindow(lastWindowBounds, bounds, forScreenPosition: false) else { throw WindowMoved() }
        return bounds
    }

    func beginRouteForward() throws -> CGEvent {
        try checkRouteInput()
        return try postCombatInput(.key(kVK_ANSI_W), at: nil)
    }

    /// 将捕获有效画面映射到系统坐标，供战斗识别框绘制使用。
    func combatDrawingBounds() throws -> CGRect {
        try checkCombatInput()
        guard let window = lastWindowBounds else { throw WindowMoved() }
        return CGRect(x: window.minX + contentBounds.minX * window.width,
                      y: window.minY + contentBounds.minY * window.height,
                      width: contentBounds.width * window.width, height: contentBounds.height * window.height)
    }

    /// 只为这一轮策略创建按下和释放事件，调用者负责在退出时倒序释放。
    func beginCombatInput(_ input: CombatInput, at recordedCursor: CGPoint? = nil) throws -> CGEvent {
        try checkCombatInput()
        return try postCombatInput(input, at: recordedCursor)
    }

    private func postCombatInput(_ input: CombatInput, at recordedCursor: CGPoint?) throws -> CGEvent {
        let events: (CGEvent, CGEvent)
        switch input {
        case .key(let code):
            events = try keyEvents(code)
        case .mouse(let number):
            let position = try recordedCursor ?? combatPointer()
            let button = [CGMouseButton.left, .right, .center][number]
            let down = [CGEventType.leftMouseDown, .rightMouseDown, .otherMouseDown][number]
            let up = [CGEventType.leftMouseUp, .rightMouseUp, .otherMouseUp][number]
            events = try (mouse(down, at: position, button: button), mouse(up, at: position, button: button))
        }
        events.0.post(tap: .cghidEventTap)
        return events.1
    }

    /// 将录制中的绝对坐标限定在捕获画面，对按住鼠标的录制发送对应拖动事件。
    func moveCombatPointer(to point: CGPoint, held: [CombatInput]) throws -> CGPoint {
        let location = try screenLocation(point)
        let button = held.compactMap { input -> Int? in
            guard case .mouse(let button) = input else { return nil }
            return button
        }.first
        let combinations: [(CGEventType, CGMouseButton)] = [
            (.leftMouseDragged, .left), (.rightMouseDragged, .right), (.otherMouseDragged, .center)
        ]
        let (type, mouseButton) = button.map { combinations[$0] } ?? (.mouseMoved, .left)
        let event = try mouse(type, at: location, button: mouseButton)
        event.post(tap: .cghidEventTap)
        return location
    }

    /// 录制的相对移动按游戏所在屏幕的像素缩放，比照原版录制 DPI。
    var combatWindowScale: Double {
        guard let bounds = lastWindowBounds,
              let screen = NSScreen.screens.first(where: { screen in
                  guard let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 else { return false }
                  return CGDisplayBounds(displayID).contains(CGPoint(x: bounds.midX, y: bounds.midY))
              }) else { return 1 }
        return screen.backingScaleFactor
    }

    /// 战斗镜头滚轮使用鼠标当前位置，避免地图操作使用的中央定位影响摇杆锁定。
    func combatScroll(_ count: Int32) throws {
        try checkCombatInput()
        let position = try combatPointer()
        guard CGPreflightPostEventAccess(),
              let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                  wheel1: count, wheel2: 0, wheel3: 0) else {
            throw MapRouteError("无法发送战斗滚轮事件。")
        }
        event.location = position
        event.setIntegerValueField(.eventSourceUserData, value: PlayCoverGame.syntheticInputTag)
        event.post(tap: .cghidEventTap)
    }

    private func combatPointer() throws -> CGPoint {
        guard let point = CGEvent(source: nil)?.location, try windowBounds().contains(point) else {
            throw MapRouteError("请将鼠标放在原神窗口内，再执行战斗鼠标操作。")
        }
        return point
    }

    /// 点击识别到的游戏窗口内位置，并等待游戏界面响应。
    func click(_ point: CGPoint) async throws {
        let location = try screenLocation(point)
        try await pressMouse(at: location, button: .left, down: .leftMouseDown, up: .leftMouseUp, hold: .milliseconds(60))
    }

    /// 让 PlayCover 先收到移动到按钮的事件，再投递点击。
    func clickMapControl(_ point: CGPoint) async throws {
        var location = try screenLocation(point, followingWindowTranslation: true)
        for _ in 0..<3 {
            try mouse(.mouseMoved, at: location, button: .left).post(tap: .cghidEventTap)
            try await Task.sleep(for: .milliseconds(45))
            let refreshedLocation = try screenLocation(point, followingWindowTranslation: true)
            if location == refreshedLocation {
                try await pressMouse(at: location, button: .left, down: .leftMouseDown, up: .leftMouseUp, hold: .milliseconds(60))
                return
            }
            location = refreshedLocation
        }
        throw WindowMoved()
    }

    /// 发送战斗鼠标键，按住和松开均受当前路线任务取消控制。
    func attack(hold: Duration = .milliseconds(85)) async throws {
        try checkForeground()
        try await pressMouse(at: combatPointer(), button: .left, down: .leftMouseDown, up: .leftMouseUp, hold: hold)
    }

    /// 鱼饵菜单由右键打开，按键释放仍绑定当前游戏进程。
    func rightClick(_ point: CGPoint) async throws {
        let location = try screenLocation(point)
        try await pressMouse(at: location, button: .right, down: .rightMouseDown, up: .rightMouseUp, hold: .milliseconds(65))
    }

    /// 抛竿和拉条在一个受取消保护的鼠标会话中调整按键状态。
    func withFishingMouse(_ operation: @MainActor (@MainActor (Bool) throws -> Void) async throws -> Void) async throws {
        try checkForeground()
        let location = try screenLocation(CGPoint(x: 0.5, y: 0.5))
        let down = try mouse(.leftMouseDown, at: location, button: .left)
        let up = try mouse(.leftMouseUp, at: location, button: .left)
        var held = false
        defer { if held { release(up) } }
        try await operation { shouldHold in
            try checkForeground()
            if held == shouldHold { return }
            (shouldHold ? down : up).post(tap: .cghidEventTap)
            held = shouldHold
        }
    }

    /// 从一个地图位置拖到另一个位置，始终限制在捕获窗口内。
    func drag(from start: CGPoint, to end: CGPoint) async throws {
        let first = try screenLocation(start)
        let last = try screenLocation(end)
        let down = try mouse(.leftMouseDown, at: first, button: .left)
        let up = try mouse(.leftMouseUp, at: last, button: .left)
        down.post(tap: .cghidEventTap)
        defer { release(up) }
        for step in 1...8 {
            try checkForeground()
            try Task.checkCancellation()
            let fraction = CGFloat(step) / 8
            let point = CGPoint(x: first.x + (last.x - first.x) * fraction, y: first.y + (last.y - first.y) * fraction)
            let drag = try mouse(.leftMouseDragged, at: point, button: .left)
            drag.post(tap: .cghidEventTap)
            try await Task.sleep(for: .milliseconds(24))
        }
    }

    /// 滚动地图缩放，在地图中央发出滚轮事件。
    func zoom(_ amount: Int32) throws {
        try scroll(amount, at: CGPoint(x: 0.5, y: 0.5))
    }

    /// 在当前确认过的窗口位置发送滚轮事件。
    func scroll(_ amount: Int32, at point: CGPoint) throws {
        let location = try screenLocation(point)
        guard CGPreflightPostEventAccess(),
              let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                  wheel1: amount, wheel2: 0, wheel3: 0) else {
            throw MapRouteError("系统无法创建地图缩放事件。")
        }
        event.location = location
        event.post(tap: .cghidEventTap)
    }

    private func pressMouse(at point: CGPoint, button: CGMouseButton, down: CGEventType, up: CGEventType, hold: Duration) async throws {
        try checkForeground()
        let press = try mouse(down, at: point, button: button)
        let releaseEvent = try mouse(up, at: point, button: button)
        press.post(tap: .cghidEventTap)
        defer { release(releaseEvent) }
        try await waitWhileFocused(for: hold)
    }

    private func waitWhileFocused(for duration: Duration) async throws {
        let deadline = ContinuousClock.now + duration
        while ContinuousClock.now < deadline {
            try checkForeground()
            try await Task.sleep(for: min(.milliseconds(40), max(.zero, deadline - ContinuousClock.now)))
        }
    }

    func release(_ event: CGEvent) {
        if PlayCoverGame.isForeground(app) { event.post(tap: .cghidEventTap) }
        else if !app.isTerminated { event.postToPid(app.processIdentifier) }
    }

    private func mouse(_ type: CGEventType, at point: CGPoint, button: CGMouseButton) throws -> CGEvent {
        guard CGPreflightPostEventAccess(),
              let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button) else {
            throw MapRouteError("无法发送游戏鼠标事件。")
        }
        event.setIntegerValueField(.eventSourceUserData, value: PlayCoverGame.syntheticInputTag)
        return event
    }

    private func screenLocation(_ point: CGPoint, followingWindowTranslation: Bool = false) throws -> CGPoint {
        try checkForeground()
        let bounds = try windowBounds()
        guard let lastWindowBounds,
              MapCaptureContent.matchesWindow(lastWindowBounds, bounds, forScreenPosition: !followingWindowTranslation) else {
            if followingWindowTranslation {
                Self.logger.notice("地图点击时窗口尺寸失效：\(String(describing: self.lastWindowBounds), privacy: .public) → \(String(describing: bounds), privacy: .public)。")
            }
            throw WindowMoved()
        }
        guard (0...1).contains(point.x), (0...1).contains(point.y) else {
            throw MapRouteError("识别到的位置超出游戏窗口。")
        }
        let location = CGPoint(x: bounds.minX + bounds.width * (contentBounds.minX + contentBounds.width * point.x),
                               y: bounds.minY + bounds.height * (contentBounds.minY + contentBounds.height * point.y))
        var display: CGDirectDisplayID = 0
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(location, 1, &display, &count) == .success, count > 0 else {
            throw MapRouteError("游戏窗口的操作位置超出了屏幕。")
        }
        return location
    }

    private func checkForeground() throws {
        try Task.checkCancellation()
        guard PlayCoverGame.isForeground(app) else { throw FocusLost() }
    }

    private func windowBounds() throws -> CGRect {
        guard let bounds = PlayCoverGame.windowBounds(windowID, processID: app.processIdentifier) else {
            throw PlayCoverGame.CaptureUnavailable()
        }
        return bounds
    }
}
