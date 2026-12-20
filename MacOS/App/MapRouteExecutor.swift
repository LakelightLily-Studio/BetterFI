import Carbon.HIToolbox
import CoreGraphics
import Foundation
import os

/// 共享的路线执行器，提供地图页、调度器和脚本一致的执行、错误与取消语义。
@MainActor
final class MapRouteExecutor {
    private enum MovementGoal: String {
        case approach, precise, face
    }

    private struct RouteMotion: Decodable, Sendable {
        let flying: Bool
        let climbing: Bool
        let leaf: Bool
    }

    /// 连续按住前进和疾跑。没有新的定位反馈时，按键会在时限内自行释放。
    @MainActor
    private final class ForwardInput {
        private let game: MapGameSession
        private var forwardUp: CGEvent?
        private var sprintUp: CGEvent?
        private var expiresAt: ContinuousClock.Instant?
        private var watchdog: Task<Void, Never>?

        init(game: MapGameSession) { self.game = game }

        func hold(sprint: Bool, keyboardSprint: Bool, for duration: Duration) throws {
            try game.checkRouteInput()
            if forwardUp == nil { forwardUp = try game.beginRouteForward() }
            if sprint {
                if sprintUp == nil { sprintUp = try game.beginRouteSprint(keyboard: keyboardSprint) }
            } else if let event = sprintUp {
                game.release(event)
                sprintUp = nil
            }
            expiresAt = .now + duration
            if watchdog == nil {
                watchdog = Task { [weak self] in
                    while let deadline = self?.expiresAt, !Task.isCancelled {
                        guard ContinuousClock.now < deadline else {
                            MapRouteExecutor.logger.debug("前进输入超时，等待新的路线定位反馈。")
                            self?.stop()
                            return
                        }
                        do { try await Task.sleep(for: min(.milliseconds(35), deadline - .now)) }
                        catch { return }
                        if !Task.isCancelled, self?.game.isFocused == false { self?.stop(); return }
                    }
                }
            }
        }

        func stop() {
            watchdog?.cancel()
            watchdog = nil
            expiresAt = nil
            if let sprintUp { game.release(sprintUp) }
            if let forwardUp { game.release(forwardUp) }
            sprintUp = nil
            forwardUp = nil
        }
    }

    private static let logger = Logger(subsystem: "io.bettergi.mac.prototype", category: "MapRoute")
    private let game: MapGameSession
    private let scene: MapRouteScene
    private let worker: MapRecognitionWorker
    private let telemetry: FaritoneRouteTelemetry?
    private let teleporter: MapRouteTeleporter
    private let gameActions: MapGameActions
    private var options: MapRouteOptions
    private let fightReference: String
    private let fightOptions: AutoFightTask.Options
    private let combo: AutoComboPlan?
    private let status: (String) -> Void
    private let pick: (CGImage) async throws -> Bool
    private let nativePick: (FaritoneRouteTelemetry, Bool) async throws -> Bool
    private let pickupNames: [String]
    private let nativeCurrent: () -> Bool
    private lazy var actionCombat = AutoFightTask(game: game, worker: worker, status: status)
    private var collectionPlans: [UUID: MapRouteCollection.Plan]?
    private var lastPosition: MapPlayerPosition?
    private var lastPositionAt: ContinuousClock.Instant?
    private var lastWalkSlot: Int?
    private var lastGuardianSkill: ContinuousClock.Instant?
    private lazy var food = AutoEatTrigger()
    private var lastGadgetUse: ContinuousClock.Instant?
    private var lastSprint: ContinuousClock.Instant?
    private var lastJump: ContinuousClock.Instant?
    private var glideAttempt: (position: MapPlayerPosition, count: Int)?
    private var observedGlide = false
    private var observedClimb = false
    private var calibration = MapRouteCalibration()
    private var startCalibrated = false
    private var headingTrials = 0
    private var sprintTrials = 0
    private var sprintConfirmed = false
    private var keyboardSprint = false

    init(game: MapGameSession, scene: MapRouteScene, method: String, options: MapRouteOptions,
         controlScheme: GameControlScheme, pickupNames: [String],
         fightReference: String, fightOptions: AutoFightTask.Options, combo: AutoComboPlan?,
         status: @escaping (String) -> Void, pick: @escaping (CGImage) async throws -> Bool,
         nativePick: @escaping (FaritoneRouteTelemetry, Bool) async throws -> Bool,
         nativeCurrent: @escaping () -> Bool) {
        self.game = game
        self.scene = scene
        self.options = options
        self.fightReference = fightReference
        self.fightOptions = fightOptions
        self.combo = combo
        self.status = status
        self.pick = pick
        self.nativePick = nativePick
        self.pickupNames = pickupNames
        self.nativeCurrent = nativeCurrent
        let telemetry = controlScheme == .faritone ? FaritoneRouteTelemetry() : nil
        self.telemetry = telemetry
        worker = MapRecognitionWorker(scene: scene, method: method, scheme: controlScheme)
        teleporter = MapRouteTeleporter(game: game, worker: worker, scene: scene, telemetry: telemetry)
        gameActions = MapGameActions(game: game, worker: worker)
    }

    func run(_ route: MapRoute) async throws {
        do {
            if let telemetry {
                guard scene == .teyvat else {
                    throw FaritoneRouteTelemetry.Failure(message: "Faritone 实验定位目前仅支持提瓦特路线，请切换控制游戏方案。")
                }
                status("正在连接 Faritone…")
                try await telemetry.start(expectedPID: game.processIdentifier,
                                          requiresPickup: !pickupNames.isEmpty,
                                          requiresRoute: route.points.contains { $0.type != "teleport" })
                Self.logger.notice("Faritone 玩家状态订阅已连接，原神 PID \(self.game.processIdentifier)。")
            }
            if telemetry != nil {
                try await execute(route)
            } else {
                try await game.withRouteCapture { try await execute(route) }
            }
        } catch {
            await telemetry?.close()
            await worker.close()
            throw error
        }
        await telemetry?.close()
        await worker.close()
    }

    private func execute(_ route: MapRoute) async throws {
        try MapRouteActions.validate(route, options: options)
        if telemetry != nil, let unsupported = route.points.firstIndex(where: {
            $0.type != "teleport" && $0.type != "orientation" && $0.moveMode == "swim"
        }) {
            throw MapRouteError("Faritone 单目标导航暂不支持第 \(unsupported + 1) 点的 \(route.points[unsupported].moveMode)，请使用原版方案。")
        }
        if let telemetry, route.points.contains(where: { needsTraversal($0) }) {
            try await telemetry.requireTraversal(motion: route.points.contains { ["fly", "climb"].contains($0.moveMode) })
        }
        let teamName = options.teamName(for: route)
        if telemetry != nil {
            guard teamName.isEmpty else { throw MapRouteError("Faritone 暂不支持切换预设队伍，请先手动选队并清空路线队伍名。") }
            if options.routeAutoEat == true {
                status("Faritone 暂不能确认营养袋，已跳过路线自动吃药。")
                Self.logger.notice("Faritone 路线跳过自动吃药，不使用截图确认道具。")
            }
            let actions = ["", "force_tp", "stop_flying", "pick_around", "use_gadget", "log_output", "combat_script", "fight"]
            if let index = route.points.firstIndex(where: { !actions.contains($0.action) }) {
                throw MapRouteError("第 \(index + 1) 点的「\(MapRouteActions.title(route.points[index].action))」仍需识图，请使用原版方案。")
            }
        }
        if !teamName.isEmpty, try await !actionCombat.routeIsCoOp() {
            try await gameActions.switchParty(named: teamName)
        }
        let enablePick = !pickupNames.isEmpty
        if enablePick {
            Self.logger.notice("沿途仅拾取 \(self.pickupNames.joined(separator: "、"), privacy: .public)")
        } else if options.autoPick && route.config["realtime_triggers"]?.object?["AutoPick"] != .bool(false) {
            Self.logger.notice("未识别到路线所需物品，本次跳过自动拾取。")
        }
        for segment in route.segments {
            try await executeSegment(segment, of: route, enablePick: enablePick)
        }
    }

    private func executeSegment(_ segment: Range<Int>, of route: MapRoute, enablePick: Bool) async throws {
        var remainingRetries = min(max(options.retryCount, 0), 5)
        var transientRetries = 4
        var retryInPlace = false
        var recovered = false
        var resumeAt = segment.lowerBound
        let startsWithTeleport = route.points[segment.lowerBound].type == "teleport"
        while true {
            var index = (startsWithTeleport && !retryInPlace) ? segment.lowerBound : resumeAt
            do {
                if telemetry == nil, !startsWithTeleport, lastPosition == nil {
                    let point = route.points[index]
                    try await worker.setRouteLocationHint(x: point.x, y: point.y)
                }
                while index < segment.upperBound {
                    try Task.checkCancellation()
                    let point = route.points[index]
                    status("\(route.name) · \(index + 1)/\(route.points.count) · \(MapRouteActions.title(point.action))")
                    Self.logger.info("\(route.name, privacy: .public) 第 \(index + 1) 点，\(point.type, privacy: .public)/\(point.moveMode, privacy: .public)，目标 (\(point.x), \(point.y))")
                    try await executePoint(point, in: route, replaying: index < resumeAt, enablePick: enablePick,
                                           next: index + 1 < segment.upperBound ? route.points[index + 1] : nil,
                                           alreadyRecovered: recovered)
                    resumeAt = max(resumeAt, index + 1)
                    index += 1
                }
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as MapGameSession.FocusLost {
                throw error
            } catch let error as PlayCoverGame.CaptureUnavailable {
                throw error
            } catch let error as FaritoneRouteTelemetry.Failure where error.permanent {
                throw FaritoneRouteTelemetry.Failure(message: "\(route.name)第 \(index + 1) 点 · \(error.message)")
            } catch let error as FaritoneRouteTelemetry.Failure {
                // 传送/切场景后的遥测热身与读数过期属瞬态故障，独立预算就地重试，不占用用户重试次数。
                guard transientRetries > 0 else {
                    throw MapRouteError("\(route.name)第 \(index + 1) 点 · \(error.message)")
                }
                transientRetries -= 1
                retryInPlace = true
                lastSprint = nil
                lastJump = nil
                glideAttempt = nil
                observedGlide = false
                observedClimb = false
                status("\(route.name)第 \(index + 1) 点 · \(error.message) 正在就地重试。")
                try await Task.sleep(for: .milliseconds(400))
            } catch {
                let failure = MapRouteError("\(route.name)第 \(index + 1) 点 · \(error.localizedDescription)")
                if error is MapRouteRecovered {
                    guard startsWithTeleport, !recovered else { throw failure }
                    recovered = true
                } else {
                    guard remainingRetries > 0 else { throw failure }
                    remainingRetries -= 1
                }
                retryInPlace = false
                lastPosition = nil
                lastPositionAt = nil
                lastWalkSlot = nil
                lastSprint = nil
                lastJump = nil
                glideAttempt = nil
                observedGlide = false
                observedClimb = false
                calibration.offset = .zero
                startCalibrated = false
                status("\(failure.message) 正在重试本段路线。")
                try await Task.sleep(for: .milliseconds(700))
            }
        }
    }

    private func executePoint(_ point: MapRoutePoint, in route: MapRoute, replaying: Bool, enablePick: Bool,
                              next: MapRoutePoint?, alreadyRecovered: Bool) async throws {
        if options.recoverAtStatue, scene == .teyvat, !options.healOnlyAtTeleport || point.type == "teleport" {
            try await healIfNeeded(near: point, alreadyRecovered: alreadyRecovered)
        }
        let splitLoot = point.action == "fight" && route.splitsMonsterLoot(at: point) && !point.isEliteFight
        let allowPickup = enablePick && !replaying && (!splitLoot || fightOptions.loot.eliteOnly != .noPickup)
        let leavesByGlider = point.action == "stop_flying" && point.moveMode == "fly" && point.type != "orientation"
        if point.moveMode != "fly" || point.type == "teleport" {
            glideAttempt = nil
            observedGlide = false
        }
        if point.moveMode != "climb" || point.type == "teleport" { observedClimb = false }
        if point.type != "teleport" { try await prepareParty(for: route) }
        if point.type == "teleport" {
            lastPosition = try await teleporter.teleport(to: point, allowExistingArrival: true)
            lastPositionAt = .now
            calibration.offset = .zero
            startCalibrated = false
        } else if point.action == "up_down_grab_leaf" {
            _ = try await game.capture()
            try await game.recenterCamera()
            try await Task.sleep(for: .milliseconds(300))
            try await move(to: point, goal: .face, enablePick: false)
            try await useFourLeafSeal(direction: point.actionParameters)
            return
        } else if point.type == "orientation" {
            try await move(to: point, goal: .face, enablePick: false)
            try await Task.sleep(for: .milliseconds(500))
        } else {
            if let telemetry {
                try game.prepareTelemetryRouteInput()
                _ = try await telemetry.waitForPosition()
                lastWalkSlot = nil
                try await switchCharacter(to: options.walkingSlot)
                try await maintainParty(guardian: true) {}
            } else { try await switchCharacter(to: options.walkingSlot) }
            do {
                if telemetry == nil {
                    if !startCalibrated { try await calibrateStart(near: point) }
                    try await calibrateGroundTravel(toward: point)
                }
            } catch is MapGameSession.WindowMoved {
                Self.logger.notice("起步校准时窗口尺寸变化，重新确认主画面后恢复路线。")
                try await teleporter.returnToFieldIfMapOpen()
                startCalibrated = true
            }
            let hint = allowPickup ? " · 仅拾取 " + pickupNames.joined(separator: "、") : ""
            status((telemetry == nil ? "正在前往路线点位" : "正在前往路线点位 · Faritone 定位") + hint)
            try await move(to: point, goal: .approach, enablePick: allowPickup, next: next)
            if let telemetry, await telemetry.arrivedByPickup { return }
            if leavesByGlider {
                if telemetry == nil {
                    try await stopFlying(point.actionParameters)
                } else {
                    let motion = try await freshMotion()
                    if motion == .gliding {
                        try await stopFlying(point.actionParameters)
                    } else if observedGlide, let telemetry {
                        try await waitForLanding(telemetry)
                    } else { throw MapRouteError("未确认滑翔或落地，已取消下落攻击。") }
                    observedGlide = false
                    glideAttempt = nil
                }
            }
            if point.type == "target" {
                if telemetry == nil { try await move(to: point, goal: .precise, enablePick: allowPickup) }
                try await Task.sleep(for: .seconds(1))
            }
        }
        if !leavesByGlider && (!replaying || ["combat_script", "stop_flying"].contains(point.action)) {
            do {
                try await act(at: point, splitLoot: splitLoot, enablePick: allowPickup)
            } catch is CancellationError {
                throw CancellationError()
            } catch where telemetry != nil && ["fight", "combat_script"].contains(point.action) {
                // 战斗可能已投递部分输入，不能按导航故障重试整段。
                throw FaritoneRouteTelemetry.Failure(message: error.localizedDescription, permanent: true)
            }
        }
        // 仅在采集目标、落地或段末补查迟到的提示，普通途径点不再停下轮询。
        if allowPickup && !observedClimb && (point.type == "target" || leavesByGlider ||
            (point.type == "path" && next == nil && point.moveMode != "fly")) {
            try await collect(limit: 5, initialWait: .milliseconds(450))
        }
    }

    private func prepareParty(for route: MapRoute) async throws {
        guard collectionPlans == nil else { return }
        let collectionPoints = route.points.filter { MapRouteCollection.handles($0.action) }
        var plans: [UUID: MapRouteCollection.Plan] = [:]
        if !collectionPoints.isEmpty || options.conditionsEnabled {
            status("\(route.name) · 识别路线队伍")
            if let telemetry {
                guard let party = try await telemetry.avatarState(), let active = party.active else {
                    throw FaritoneRouteTelemetry.Failure(message: "Faritone 未能读取当前队伍。")
                }
                options.applyAvatarRules(to: party.members.map { CombatStrategyLibrary.avatar(recognizedName: $0.name) }, activeSlot: active.slot)
                collectionPlans = [:]
                return
            }
            let (party, active) = try await actionCombat.routeParty(override: fightOptions.teamOverride)
            options.applyAvatarRules(to: party, activeSlot: active)
            for point in collectionPoints {
                plans[point.id] = try MapRouteCollection.plan(for: point, party: party, slot: options.actionSlot(for: point.action))
            }
        }
        collectionPlans = plans
    }

    private func routePosition(local: Bool = true) async throws -> MapPlayerPosition? {
        let frame = try await game.capture(native: true)
        let command: MapRecognitionWorker.Command = local ? .trackRouteCrop : .locateRouteCrop
        let position = try await worker.recognize(MapPlayerPosition?.self, command: command, image: frame)
        try game.checkRouteInput()
        return position
    }

    private func stableRoutePosition() async throws -> MapPlayerPosition? {
        var positions: [MapPlayerPosition] = []
        for index in 0..<3 {
            if index > 0 { try await Task.sleep(for: .milliseconds(60)) }
            guard let position = try await routePosition(local: index > 0) else { return nil }
            positions.append(position)
        }
        return MapRouteCalibration.stablePosition(positions)
    }

    /// 先确认原生小地图稳定，再用独立的大地图玩家图标计算同一地点的偏移。
    private func calibrateStart(near point: MapRoutePoint) async throws {
        status("正在校准路线起点和镜头…")
        guard let beforeMap = try await stableRoutePosition(), beforeMap.distance(to: point) < 500 else {
            Self.logger.notice("起点小地图未稳定，本段继续等待路线定位。")
            startCalibrated = true
            return
        }
        let marker = try await teleporter.readPlayerAnchor(near: beforeMap)
        let afterMap = try await stableRoutePosition()
        if let marker, let afterMap, beforeMap.distance(to: afterMap) <= 2.5,
           let correction = MapRouteCalibration.anchorOffset(from: afterMap, to: marker.position, uncertainty: marker.uncertainty) {
            calibration.offset = correction
            Self.logger.notice("起点大地图地标已复核，小地图校正量 (\(correction.x), \(correction.y))。")
        } else {
            Self.logger.notice("起点缺少可复核的大地图玩家标记，沿用原生小地图坐标。")
        }
        lastPosition = afterMap ?? beforeMap
        lastPositionAt = .now
        if calibration.cameraDegreesPerPixel == nil, let afterMap, afterMap.confidence >= 0.2 {
            try await calibrateCamera(from: afterMap)
        }
        startCalibrated = true
    }

    /// 原地做一正一反的镜头输入，确认视角响应方向与幅度。
    private func calibrateCamera(from before: MapPlayerPosition) async throws {
        let pixels = 72
        try game.rotate(dx: pixels)
        try await Task.sleep(for: .milliseconds(190))
        let right = try await routePosition()
        try game.rotate(dx: -pixels)
        try await Task.sleep(for: .milliseconds(190))
        guard let right, let restored = try await routePosition(),
              right.confidence >= 0.2, restored.confidence >= 0.2,
              before.distance(to: right) <= 2.5, before.distance(to: restored) <= 2.5 else { return }
        let first = MapRouteCalibration.angleDifference(right.heading, before.heading)
        let second = MapRouteCalibration.angleDifference(restored.heading, right.heading)
        calibration.cameraDegreesPerPixel = MapRouteCalibration.cameraGain(first, second, pixels: pixels)
        if let gain = calibration.cameraDegreesPerPixel {
            Self.logger.notice("已测得镜头响应 \(gain) 度/像素。")
        } else {
            Self.logger.notice("镜头正反向响应未达校准条件，角度变化 \(first)°、\(second)°。")
        }
    }

    /// 借用路线前方两段短距离直走确认朝向，再对比原生疾跑的位移。
    private func calibrateGroundTravel(toward point: MapRoutePoint) async throws {
        let checkHeading = headingTrials < 2 && ["walk", "run", "dash"].contains(point.moveMode)
        let checkSprint = !sprintConfirmed && sprintTrials < 2 && point.moveMode == "run"
        let minimumDistance = checkSprint ? 28.0 : 15.0
        guard checkHeading || checkSprint,
              let lastPosition, calibration.apply(to: lastPosition).distance(to: point) >= minimumDistance else { return }
        let frame = try await game.capture()
        let motion = try await readMotion(frame)
        guard !motion.flying, !motion.climbing else { return }
        try await move(to: point, goal: .face, enablePick: false)
        guard let start = try await routePosition(), start.confidence >= 0.2,
              calibration.apply(to: start).distance(to: point) >= minimumDistance else { return }
        if checkHeading { headingTrials += 1 }
        guard let first = try await sampleGroundStep(from: start),
              let second = try await sampleGroundStep(from: first.end),
              abs(MapRouteCalibration.angleDifference(first.end.heading, start.heading)) <= 6 else { return }
        if checkHeading,
           let correction = MapRouteCalibration.headingCorrection(first.headingOffset, second.headingOffset) {
            calibration.headingOffset = correction
            headingTrials = 2
            Self.logger.notice("用两次直走位移校正朝向 \(correction)°。")
        }
        guard checkSprint, calibration.apply(to: second.end).distance(to: point) >= 17 else { return }
        sprintTrials += 1
        let normal = (first.speed + second.speed) / 2
        var sprintStart = second.end
        for keyboard in [keyboardSprint, !keyboardSprint] {
            guard calibration.apply(to: sprintStart).distance(to: point) >= 13,
                  let trial = try await sampleGroundStep(from: sprintStart, keyboardSprint: keyboard) else { break }
            let confirmed = MapRouteCalibration.sprintAccelerated(walkSpeed: normal, sprintSpeed: trial.speed)
            Self.logger.notice("疾跑验证 \(keyboard ? "左 Shift" : "鼠标右键", privacy: .public)，普通前进 \(normal)，疾跑 \(trial.speed) 地图单位/秒，确认 \(confirmed)。")
            if confirmed {
                keyboardSprint = keyboard
                sprintConfirmed = true
                return
            }
            sprintStart = trial.end
        }
        Self.logger.notice("此次位移未能确认疾跑加速，保留 PC 原生疾跑输入，后续路段可复核。")
    }

    private func sampleGroundStep(from start: MapPlayerPosition, keyboardSprint: Bool? = nil) async throws
        -> (end: MapPlayerPosition, speed: Double, headingOffset: Double)? {
        let hold: Duration = .milliseconds(650)
        let forward = try game.beginRouteForward()
        do {
            defer { game.release(forward) }
            let sprint = if let keyboardSprint { try game.beginRouteSprint(keyboard: keyboardSprint) } else { nil as CGEvent? }
            defer { if let sprint { game.release(sprint) } }
            try await Task.sleep(for: hold)
        }
        try await Task.sleep(for: .milliseconds(160))
        guard let end = try await routePosition(), end.confidence >= 0.2,
              abs(MapRouteCalibration.angleDifference(end.heading, start.heading)) <= 6 else { return nil }
        lastPosition = end
        lastPositionAt = .now
        let distance = start.distance(to: end)
        let offset = MapRouteCalibration.angleDifference(start.bearing(toX: end.x, y: end.y), start.heading)
        guard (2.5...24).contains(distance), abs(offset) <= 35 else { return nil }
        return (end, distance / (hold / .seconds(1)), offset)
    }

    private func healIfNeeded(near point: MapRoutePoint, alreadyRecovered: Bool) async throws {
        if let telemetry {
            if point.type == "teleport", try await telemetry.isMapPage() { return }
            guard let state = try await telemetry.avatarState(), let active = state.active, active.health.source == .hud else {
                throw FaritoneRouteTelemetry.Failure(message: "Faritone 未确认当前生命值。")
            }
            guard active.health.needsRecovery || state.canRevive else { return }
        } else if try await !gameActions.needsHealing() { return }
        guard !alreadyRecovered else { throw MapRouteError("本段路线已尝试神像恢复，当前角色仍为低血量。") }
        status("低血量，正前往七天神像。")
        let current = lastPosition.map { calibration.apply(to: $0) }.map { MapRoutePoint(x: $0.x, y: $0.y) } ?? point
        _ = try await teleporter.teleport(to: current, only: "Goddess")
        try await Task.sleep(for: .seconds(4))
        throw MapRouteRecovered()
    }

    private func needsTraversal(_ point: MapRoutePoint) -> Bool {
        guard point.type != "teleport", point.type != "orientation" else { return false }
        return point.moveMode != "walk" || options.sprintWhileWalking
    }

    private func freshMotion() async throws -> FaritoneRouteTelemetry.Motion {
        try game.checkRouteInput()
        guard let telemetry else { throw MapRouteError("角色运动订阅未连接。") }
        return try await telemetry.currentMotion()
    }

    private func traversal(for point: MapRoutePoint) -> FaritoneRouteTelemetry.Traversal {
        let mode = point.moveMode
        let enterOnly = mode == "fly" && point.type == "path"
        return .init(enterOnly: enterOnly, sprintUntil: mode == "run" ? 20 : nil) { [self] position in
            let distance = position.distance(to: point)
            let now = ContinuousClock.now
            if mode == "dash" || (mode == "walk" && options.sprintWhileWalking) {
                let interval: Duration = mode == "dash" ? .seconds(1) : .milliseconds(2500)
                guard distance > 20, lastSprint.map({ now - $0 >= interval }) ?? true else { return nil }
                lastSprint = now
                return .sprint
            }
            if mode == "climb" || mode == "fly" {
                let motion = try await freshMotion()
                if motion == .climbing && !observedClimb { status("已确认攀爬，继续向上移动…") }
                observedClimb = motion == .climbing
                if motion == .gliding {
                    if !observedGlide { status("已确认开翼，正在滑翔…") }
                    observedGlide = true
                }
                if mode == "climb" || motion == .gliding || motion == .climbing || motion == .swimming {
                    if motion == .gliding { glideAttempt = (position, 2) }
                    return nil
                }
            }
            // 对齐原版 PathExecutor 的 fly 分支：每轮判定未滑翔就 Jump（200+100ms）。
            // 旧 allowGlideJump 的 2 次/9m/1500ms 配额会让开翼晚约 1 秒。
            guard mode == "jump" || mode == "fly", distance > 7,
                  lastJump.map({ now - $0 >= .milliseconds(mode == "fly" ? 300 : 650) }) ?? true else { return nil }
            lastJump = now
            return .jump
        }
    }

    private func move(to point: MapRoutePoint, goal: MovementGoal = .approach, enablePick: Bool,
                      next: MapRoutePoint? = nil) async throws {
        if let telemetry {
            try game.prepareTelemetryRouteInput()
            let travel = goal == .approach && needsTraversal(point) ? traversal(for: point) : nil
            let radius = goal == .face ? 0.5 : point.faritoneRadius(before: next)
            lastPosition = try await telemetry.navigate(to: point, radius: radius, faceOnly: goal == .face, traversal: travel,
                                                       pickupNames: enablePick ? pickupNames : []) { [self] in
                try game.checkRouteInput()
                guard nativeCurrent() else { throw FaritoneRouteTelemetry.Failure(message: "控制方案已更改，请重新启动路线。", permanent: true) }
            }
            lastPositionAt = .now
            return
        }
        let deadline = ContinuousClock.now + .seconds(goal == .approach ? 240 : 25)
        let tolerance: Double = goal == .approach ? 4 : goal == .precise ? 2 : 0.5
        let forward = ForwardInput(game: game)
        defer { forward.stop() }
        var stillSince: (position: MapPlayerPosition, time: ContinuousClock.Instant)?
        var nextPick = ContinuousClock.now
        var nextPositionLog = ContinuousClock.now
        var nextTurn = ContinuousClock.now
        var windowChanges = 0
        var turnAttempts = 0
        var lastLargeTurnError: Double?
        var headingMisses = 0
        var recoveryCount = 0
        var misses = 0
        var steps = 0
        var attemptedBigMapFallback = false
        var recoveryHint: (x: Double, y: Double)?

        while ContinuousClock.now < deadline {
            do {
                let frame = try await game.capture(native: true)
                let capturedAt = ContinuousClock.now
                let command: MapRecognitionWorker.Command = if misses == 3 {
                    .relocateRouteCrop
                } else if lastPosition != nil && misses < 2 {
                    .trackRouteCrop
                } else {
                    .locateRouteCrop
                }
                let raw = try await worker.recognize(MapPlayerPosition?.self, command: command, image: frame)
                let candidate = raw.map { calibration.apply(to: $0) }
                try game.checkRouteInput()
                windowChanges = 0
                let previous = recoveryHint ?? lastPosition.map { raw in
                    let position = calibration.apply(to: raw)
                    return (position.x, position.y)
                }
                let elapsed = lastPositionAt.map { (capturedAt - $0) / .seconds(1) } ?? 0
                let maxDisplacement = recoveryHint == nil ? min(110, 22 + 35 * elapsed) : 100
                let tooFar = goal != .face && candidate.map { $0.distance(to: point) > 500 } == true
                guard let position = candidate, !tooFar,
                      previous.map({ hypot($0.x - position.x, $0.y - position.y) <= maxDisplacement }) ?? true else {
                    misses += 1
                    if misses == 1 {
                        if let candidate {
                            Self.logger.notice("拒绝路线定位 (\(candidate.x), \(candidate.y))，目标 (\(point.x), \(point.y))，本次最大位移 \(maxDisplacement)")
                        } else {
                            Self.logger.debug("路线暂时未定位，等待新的位置。")
                        }
                    }
                    if misses == 1, candidate == nil, let lastPosition, calibration.apply(to: lastPosition).distance(to: point) > 10 {
                        // 只复查一次局部位置，沿用上一帧的按键截止时间。
                        try await Task.sleep(for: .milliseconds(30))
                        continue
                    }
                    forward.stop()
                    stillSince = nil
                    if misses >= 5 { throw MapRouteError("连续无法确认小地图位置。请检查小地图方向锁定和所选地图。") }
                    if misses == 2, !attemptedBigMapFallback,
                       point.usesBigMapFallback(for: tooFar ? "pathTooFar" : "unrecognized") {
                        attemptedBigMapFallback = true
                        status("小地图定位异常，正在尝试大地图定位。")
                        if let bounds = try await teleporter.readLocationHint() {
                            recoveryHint = ((bounds.left + bounds.right) / 2, (bounds.top + bounds.bottom) / 2)
                        }
                    }
                    if let hint = recoveryHint ?? previous {
                        try await worker.setRouteLocationHint(x: hint.x - calibration.offset.x, y: hint.y - calibration.offset.y)
                    }
                    try await Task.sleep(for: .milliseconds(140))
                    continue
                }
                lastPosition = raw
                lastPositionAt = capturedAt
                recoveryHint = nil
                misses = 0
                let distance = position.distance(to: point)
                if capturedAt >= nextPositionLog {
                    Self.logger.debug("小地图 (\(position.x), \(position.y))，距目标 \(distance)，朝向 \(position.heading)，置信度 \(position.confidence)")
                    nextPositionLog = capturedAt + .seconds(1)
                }
                // 全图匹配完成时画面可能已经变化，下一轮取新帧后才确认到达或恢复输入。
                guard ContinuousClock.now - capturedAt < .milliseconds(300) else {
                    forward.stop()
                    stillSince = nil
                    continue
                }
                if distance <= tolerance { return }

                guard position.confidence >= 0.2 else {
                    headingMisses += 1
                    if headingMisses > 1 || distance <= 10 {
                        forward.stop()
                        stillSince = nil
                    }
                    if headingMisses >= 10 { throw MapRouteError("无法读取镜头朝向。请确认小地图方向锁定和键鼠界面。") }
                    try await Task.sleep(for: .milliseconds(45))
                    continue
                }
                headingMisses = 0
                let difference = MapRouteCalibration.angleDifference(position.bearing(to: point), position.heading)
                let steering = MapRouteSteering(mode: point.moveMode, distance: distance)
                let turnWhileAdvancing = goal == .approach && steering.turnsWhileAdvancing
                if !turnWhileAdvancing, abs(difference) > (goal == .approach ? 18 : 5) {
                    forward.stop()
                    stillSince = nil
                    let ratio = calibration.cameraDegreesPerPixel.map { 0.72 / $0 } ?? (abs(difference) > 45 ? 3.0 : 1.7)
                    try game.rotate(dx: Int(min(300, max(-300, (difference * ratio).rounded()))))
                    try await Task.sleep(for: .milliseconds(105))
                    turnAttempts += 1
                    if turnAttempts >= 20 { throw MapRouteError("镜头未能转向路线目标。") }
                    continue
                }
                if goal == .face { return }

                if goal == .precise {
                    turnAttempts = 0
                    guard steps < 25 else { throw MapRouteError("精确接近目标点超时。") }
                    try await game.moveForward(for: .milliseconds(60))
                    steps += 1
                    try await Task.sleep(for: .milliseconds(65))
                    continue
                }

                if ["walk", "run", "dash"].contains(point.moveMode) {
                    if let still = stillSince, hypot(position.x - still.position.x, position.y - still.position.y) <= 3 {
                        if capturedAt - still.time >= .seconds(5) {
                            forward.stop()
                            guard recoveryCount < 2 else { throw MapRouteError("路线卡住，尝试脱困后仍无法前进。") }
                            recoveryCount += 1
                            Self.logger.notice("小地图位置 5 秒内变化不足 3 个地图单位，后退并侧移脱困。")
                            try await game.key(kVK_ANSI_S, .milliseconds(220))
                            try await game.key(recoveryCount == 1 ? kVK_ANSI_A : kVK_ANSI_D, .milliseconds(330))
                            stillSince = nil
                            continue
                        }
                    } else {
                        stillSince = (position, capturedAt)
                    }
                }

                if goal == .approach && point.moveMode != "jump" && point.moveMode != "fly" {
                    try await maintainParty(guardian: ["walk", "swim"].contains(point.moveMode) && distance > 10) {
                        forward.stop()
                    }
                }
                guard ContinuousClock.now - capturedAt < .milliseconds(300) else {
                    forward.stop()
                    stillSince = nil
                    continue
                }
                let error = abs(difference)
                if !turnWhileAdvancing || error <= 45 {
                    turnAttempts = 0
                    lastLargeTurnError = nil
                }
                try forward.hold(sprint: goal == .approach && point.moveMode == "run" && distance > 20,
                                 keyboardSprint: keyboardSprint, for: goal == .precise ? .milliseconds(200) : steering.forwardTimeout)
                if turnWhileAdvancing, capturedAt >= nextTurn {
                    let dx = steering.movingTurnDelta(for: difference, cameraGain: calibration.cameraDegreesPerPixel)
                    if dx != 0 {
                        if error > 45 {
                            turnAttempts = lastLargeTurnError.map { error < $0 - 5 } == true ? 0 : turnAttempts + 1
                            lastLargeTurnError = error
                            guard turnAttempts < 20 else { throw MapRouteError("持续前进时镜头未能转向路线目标。") }
                        }
                        try game.rotate(dx: dx)
                        nextTurn = capturedAt + .milliseconds(90)
                    }
                }
                if goal == .approach {
                    try await performMovementAction(mode: point.moveMode, distance: distance, position: position, frame: frame)
                }
                if enablePick, capturedAt >= nextPick {
                    if try await pick(game.standardRouteFrame(frame)) {
                        nextPick = .now + .milliseconds(125)
                    } else {
                        nextPick = capturedAt + .milliseconds(160)
                    }
                }
                try await Task.sleep(for: max(.zero, .milliseconds(65) - (ContinuousClock.now - capturedAt)))
            } catch is MapGameSession.WindowMoved {
                forward.stop()
                stillSince = nil
                windowChanges += 1
                guard windowChanges < 4 else { throw MapGameSession.WindowMoved() }
                try await Task.sleep(for: .milliseconds(80))
            }
        }
        throw MapRouteError(goal == .face ? "朝向目标点超时。" : "走向目标点超时。")
    }

    private func performMovementAction(mode: String, distance: Double, position: MapPlayerPosition, frame: CGImage) async throws {
        let now = ContinuousClock.now
        let sprintInterval: Duration = mode == "dash" ? .seconds(1) : .milliseconds(2500)
        if distance > 20, mode == "dash" || (mode == "walk" && options.sprintWhileWalking),
           lastSprint.map({ now - $0 >= sprintInterval }) ?? true {
            let sprintUp = try game.beginRouteSprint(keyboard: keyboardSprint)
            defer { game.release(sprintUp) }
            try await Task.sleep(for: .milliseconds(75))
            lastSprint = now
        }
        guard mode == "jump" || mode == "fly", distance > 7,
              lastJump.map({ now - $0 >= .milliseconds(mode == "fly" ? 300 : 650) }) ?? true else { return }

        if mode == "fly" {
            let image = try game.standardRouteFrame(frame)
            let motion = try await readMotion(image)
            if motion.flying || motion.climbing {
                if motion.flying { glideAttempt = (position, 2) }
                return
            }
        }
        try await game.key(kVK_Space, .milliseconds(70))
        lastJump = .now
    }

    private func readMotion(_ frame: CGImage) async throws -> RouteMotion {
        try await worker.recognize(RouteMotion.self, command: .routeMotion, image: frame)
    }

    /// 普通跳跃图标在空中也会出现，须由连续新帧确认高度稳定。
    private func waitForLanding(_ telemetry: FaritoneRouteTelemetry) async throws {
        var stable: FaritoneRouteTelemetry.Observation?
        for _ in 0..<75 {
            try await Task.sleep(for: .milliseconds(200))
            try game.checkRouteInput()
            guard let sample = try await telemetry.latest() else { stable = nil; continue }
            if sample.motion == .ground || sample.motion == .swimming { return }
            guard sample.motion == .jumpAvailable, let height = sample.altitude else { stable = nil; continue }
            if let first = stable, let initial = first.altitude, abs(initial - height) < 0.1 {
                if sample.sequence > first.sequence, sample.sampledAt - first.sampledAt >= .milliseconds(500) { return }
            } else { stable = sample }
        }
        throw MapRouteError("Faritone 未确认落地或入水。")
    }

    /// 先收翼及攻击，等飞行提示消失后才进行目标点的精确接近。
    private func stopFlying(_ parameters: String) async throws {
        if let telemetry {
            guard try await freshMotion() == .gliding else { throw MapRouteError("当前未处于滑翔状态。") }
            let check: @MainActor @Sendable () throws -> Void = { [game] in try game.checkRouteInput() }
            if let wait = Int(parameters), (0...15000).contains(wait) {
                try await telemetry.routeInput(.jump, check: check)
                try await Task.sleep(for: .milliseconds(wait))
                guard try await freshMotion() == .airborne else { throw MapRouteError("收翼后未确认腾空状态。") }
                try await telemetry.routeInput(.jump, check: check)
                try await Task.sleep(for: .milliseconds(300))
            }
            try await telemetry.routeInput(.attack, check: check)
            try await waitForLanding(telemetry)
            return
        }
        if let wait = Int(parameters), (0...15000).contains(wait) {
            try await game.key(kVK_Space)
            try await Task.sleep(for: .milliseconds(wait))
            try await game.key(kVK_Space)
            try await Task.sleep(for: .milliseconds(300))
        }
        try await game.attack()
        for _ in 0..<50 {
            try await Task.sleep(for: .milliseconds(300))
            if try await !readMotion(game.capture()).flying { return }
        }
        throw MapRouteError("下落攻击后仍处于飞行状态。")
    }

    /// 转动镜头搜索四叶印，连续两帧识别到同一类提示后才交互。
    private func useFourLeafSeal(direction: String) async throws {
        let initialDirection = direction.isEmpty || direction == "up" ? -1 : 1
        var detections = 0
        for step in 0..<40 {
            if try await readMotion(game.capture()).leaf {
                detections += 1
                if detections == 2 {
                    try game.checkCombatInput()
                    try await game.key(kVK_ANSI_T)
                    try await Task.sleep(for: .milliseconds(200))
                    try await game.recenterCamera()
                    for _ in 0..<20 {
                        if try await readMotion(game.capture()).flying {
                            lastPosition = nil
                            return
                        }
                        try await game.key(kVK_Space)
                        try await Task.sleep(for: .milliseconds(500))
                    }
                    throw MapRouteError("使用四叶印后未确认进入飞行状态。")
                }
                try await Task.sleep(for: .milliseconds(150))
                continue
            }
            detections = 0
            try game.checkCombatInput()
            let sign = (step / 10).isMultiple(of: 2) ? initialDirection : -initialDirection
            try game.rotate(dx: 0, dy: sign * 140)
            try await Task.sleep(for: .milliseconds(100))
        }
        try await game.recenterCamera()
        throw MapRouteError("找不到四叶印交互提示。")
    }

    /// 根据设置定期释放生存位战技或使用小道具，然后切回行走位。
    private func maintainParty(guardian: Bool, beforeAction: () async -> Void) async throws {
        let now = ContinuousClock.now
        let interval = Duration.seconds(options.guardianIntervalSeconds)
        if guardian, options.guardianSlot > 0, options.walkingSlot > 0, interval > .zero,
           lastGuardianSkill.map({ now - $0 >= interval }) ?? true {
            await beforeAction()
            try await switchCharacter(to: options.guardianSlot)
            if let telemetry {
                try await telemetry.pressSkill(milliseconds: options.guardianHold ? 700 : 100) { [game] in try game.checkRouteInput() }
            } else { try await game.key(kVK_ANSI_E, options.guardianHold ? .milliseconds(700) : .milliseconds(100)) }
            try await Task.sleep(for: .milliseconds(330))
            try await switchCharacter(to: options.walkingSlot)
            lastGuardianSkill = .now
        }
        // 原生接口未核实营养袋类型时，不截图补判，也不能把任意 Z 道具当成药品。
        if telemetry == nil, options.routeAutoEat == true {
            await beforeAction()
            let image = try await game.capture()
            let captured = ContinuousClock.now
            try await food.processFood(image, displayedAt: captured, maxAge: .milliseconds(200),
                checkInterval: .milliseconds(150), eatInterval: .seconds(1), canRecover: nil,
                canRevive: false, isCurrent: { game.isFocused && !Task.isCancelled }) { _ in
                try game.checkRouteInput()
                try await useGadget()
                return true
            }
        }
        let gadgetInterval = Duration.milliseconds(options.gadgetIntervalMs)
        if gadgetInterval > .zero, lastGadgetUse.map({ now - $0 >= gadgetInterval }) ?? true {
            await beforeAction()
            try await useGadget()
            try await Task.sleep(for: .milliseconds(100))
            lastGadgetUse = .now
        }
    }

    private func useGadget() async throws {
        if let telemetry {
            try await telemetry.routeInput(.gadget) { [game] in try game.checkRouteInput() }
        } else { try await game.key(kVK_ANSI_Z) }
    }

    private func switchCharacter(to slot: Int) async throws {
        guard slot > 0, MapRouteOptions.slotKeys.indices.contains(slot - 1), slot != lastWalkSlot else { return }
        if let telemetry {
            guard let party = try await telemetry.avatarState(), let active = party.active else {
                throw FaritoneRouteTelemetry.Failure(message: "Faritone 无法确认当前出战角色。")
            }
            try game.checkRouteInput()
            if active.slot != slot { try await telemetry.switchAvatar(slot, in: party) }
            lastWalkSlot = slot
            return
        }
        try await game.key(MapRouteOptions.slotKeys[slot - 1])
        try await Task.sleep(for: .milliseconds(280))
        lastWalkSlot = slot
    }

    private func collect(limit: Int, initialWait: Duration = .zero) async throws {
        guard !pickupNames.isEmpty else { return }
        let deadline = ContinuousClock.now + initialWait
        var picked = 0
        repeat {
            let didPick = if let telemetry { try await nativePick(telemetry, false) }
                else { try await pick(try await game.capture()) }
            if didPick {
                picked += 1
                try await Task.sleep(for: .milliseconds(150))
            } else {
                guard picked == 0, ContinuousClock.now < deadline else { break }
                try await Task.sleep(for: .milliseconds(90))
            }
        } while picked < limit
        if picked > 0 { Self.logger.info("点位到达后发送 \(picked) 次拾取按键。") }
    }

    private func act(at point: MapRoutePoint, splitLoot: Bool, enablePick: Bool) async throws {
        if MapRouteCollection.handles(point.action) {
            guard let plan = collectionPlans?[point.id] else { throw MapRouteError("路线采集队伍尚未确认。") }
            try await executeCollection(plan, at: point)
            return
        }
        switch point.action {
        case "", "force_tp": break
        case "log_output":
            if !point.actionParameters.isEmpty { status(point.actionParameters) }
        case "use_gadget":
            try await useGadget()
            try await Task.sleep(for: .milliseconds(300))
        case "stop_flying":
            try await stopFlying(point.actionParameters)
        case "pick_around":
            try await pickAround(turns: min(max(Int(point.actionParameters) ?? 1, 1), 6))
        case "combat_script":
            defer { lastWalkSlot = nil }
            try await AutoFightTask(game: game, worker: worker, status: status).runOnce(
                MapCombatCommands.parse(point.actionParameters), teamOverride: fightOptions.teamOverride)
            lastWalkSlot = nil
        case "fight":
            let script = point.actionParameters.isEmpty ? options.fightStrategy : point.actionParameters
            var runOptions = fightOptions
            runOptions.pickDuringCombat = enablePick && (!splitLoot || runOptions.loot.eliteOnly != .noPickup)
            if splitLoot && runOptions.loot.eliteOnly != .closed {
                runOptions.loot.scan = false
                runOptions.loot.gather = false
            }
            func fight() async throws {
                let task = AutoFightTask(game: game, worker: worker, status: status, nativePick: {
                    try await self.nativePick($0, false)
                }) { image in
                    return try await self.pick(image)
                }
                defer { lastWalkSlot = nil }
                if script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    try await task.run(CombatStrategyLibrary.candidates(for: fightReference, combo: combo),
                                       autoMatch: CombatStrategyLibrary.isAutomatic(fightReference), options: runOptions,
                                       requireConfirmedFinish: true)
                } else {
                    try await task.run(MapCombatCommands.parse(script), options: runOptions, requireConfirmedFinish: true)
                }
            }
            do {
                try await fight()
            } catch is AutoFightTask.Swimming {
                status("自动战斗 · 游泳中，尝试返回战斗点")
                var recoveryPoint = point
                recoveryPoint.moveMode = "swim"
                lastPosition = nil
                try await move(to: recoveryPoint, enablePick: false)
                do {
                    try await fight()
                } catch is AutoFightTask.Swimming where scene == .teyvat {
                    try await recoverFight(near: point, dismissRevival: false)
                }
            } catch is AutoFightTask.Defeated where scene == .teyvat {
                try await recoverFight(near: point, dismissRevival: true)
            }
        case "fishing":
            try await MapFishingTask(game: game, worker: worker).run()
            lastPosition = nil
            lastWalkSlot = nil
        case "set_time":
            try await gameActions.setTime(point.actionParameters)
        case "exit_and_relogin":
            try await gameActions.relogin()
            lastPosition = nil
            lastWalkSlot = nil
        case "wonderland_cycle":
            try await gameActions.visitWonderland()
            lastPosition = nil
            lastWalkSlot = nil
        default:
            throw MapRouteError("未实现动作「\(point.action)」。")
        }
    }

    private func executeCollection(_ plan: MapRouteCollection.Plan, at point: MapRoutePoint) async throws {
        defer { lastWalkSlot = nil }
        switch plan {
        case .script(let commands): try await actionCombat.runRouteCommands(commands)
        case .linnea(let slot, let shots, let rounds):
            try await actionCombat.selectRouteCharacter(slot)
            try await MapLinneaMiningTask(game: game, worker: worker).run(shots: shots, rounds: rounds)
        }
        try await Task.sleep(for: .milliseconds(650))
        if ["mining", "linnea_mining"].contains(point.action) {
            if !point.actionParameters.localizedCaseInsensitiveContains("disablePickupAround") { try await pickAround(turns: 1) }
        } else {
            try await collect(limit: 8)
        }
    }

    private func recoverFight(near point: MapRoutePoint, dismissRevival: Bool) async throws -> Never {
        status("自动战斗 · 前往七天神像恢复")
        try await teleporter.recoverFight(near: point, dismissRevival: dismissRevival)
        throw MapRouteRecovered()
    }

    private func pickAround(turns: Int) async throws {
        for _ in 0..<turns {
            if let telemetry {
                for key in [FaritoneRouteTelemetry.RouteKey.left, .forward, .right, .back] {
                    try await telemetry.routeInput(key, milliseconds: 260) { [game] in try game.checkRouteInput() }
                    try await collect(limit: 4)
                }
                continue
            }
            for key in [kVK_ANSI_A, kVK_ANSI_W, kVK_ANSI_D, kVK_ANSI_S] {
                try await game.key(key, .milliseconds(260))
                try await collect(limit: 4)
            }
        }
    }
}
