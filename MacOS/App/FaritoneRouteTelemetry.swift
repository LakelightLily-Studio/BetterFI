import Darwin
import Foundation
import os

/// 读取 Faritone v1 的本机 JSONL 遥测。一条路线独占一个订阅。
actor FaritoneRouteTelemetry {
    private static let routeLog = Logger(subsystem: "io.bettergi.mac.prototype", category: "MapRoute")
    struct Failure: LocalizedError {
        let message: String
        var permanent: Bool = false
        var errorDescription: String? { message }
    }

    struct Observation: Sendable {
        let position: MapPlayerPosition
        let altitude: Double?
        let motion: Motion?
        let sampledAt: ContinuousClock.Instant
        let sequence: UInt64
    }

    /// 仅接受已知的角色运动。过场、载具和缺失读数都不能当作落地。
    enum Motion: Sendable {
        case ground, airborne, gliding, climbing, swimming, jumpAvailable

        init?(_ name: String?, jumpAction: String? = nil) {
            switch name {
            case nil, "MotionNone":
                switch jumpAction {
                case "jump": self = .jumpAvailable
                case "glide": self = .gliding
                case "climb": self = .climbing
                default: return nil
                }
            case "MotionStandby", "MotionStandbyMove", "MotionWalk", "MotionRun", "MotionDash", "MotionDashBeforeShake",
                 "MotionGoUpstairs", "MotionFallOnGround", "MotionLandSpeed", "MotionDangerStandby", "MotionDangerStandbyMove",
                 "MotionDangerWalk", "MotionDangerRun", "MotionDangerDash": self = .ground
            case "MotionJump", "MotionDrop", "MotionJumpOffWall": self = .airborne
            case "MotionFly", "MotionPoweredFly", "MotionFlyIdle", "MotionFlySlow", "MotionFlyFast": self = .gliding
            case "MotionClimb", "MotionClimbJump", "MotionStandbyToClimb", "MotionJumpUpWallForStandby",
                 "MotionLadderIdle", "MotionLadderMove", "MotionStandbyToLadder", "MotionLadderToStandby": self = .climbing
            case "MotionSwimIdle", "MotionSwimMove", "MotionSwimDash", "MotionSwimJump": self = .swimming
            default: return nil
            }
        }
    }

    struct Traversal: Sendable {
        enum Pulse: String, Sendable { case jump = "Space", sprint = "ShiftLeft" }
        let enterOnly: Bool
        let sprintUntil: Double?
        let feedback: @MainActor @Sendable (MapPlayerPosition) async throws -> Pulse?
    }

    struct Option: Decodable, Sendable {
        let name, token: String
        let selected: Bool
    }

    struct HUDLabel: Encodable, Sendable {
        let version = 1
        let scene_id, slot: Int
        let identity: String
        let uptime_ms: UInt64
        let text, foreground, background: String
        let size, dx, dy, x, y: Double
    }

    private struct Page: Decodable {
        let version: Int
        let revision, page: String
        let ready, in_world, foreground_verified: Bool
        let uptime_ms: UInt64
        let mini_map_active: Bool?

        var valid: Bool {
            version == 1 && UUID(uuidString: revision) != nil && ready && foreground_verified
                && (page == "hud") == in_world && FaritoneRouteTelemetry.fresh(uptime_ms)
        }
    }

    struct AlbumRequest: Decodable, Sendable, Equatable {
        let difficulty: Int
        let canorus: Bool
    }

    struct MusicHits: Decodable, Sendable {
        enum Phase: String, Decodable, Sendable {
            case waiting, playing, paused, finished, ended, unsupported, unavailable, album
        }

        let phase: Phase
        let play_time_ms: Double?
        let binding: String?
        let title: String?
        let difficulty: Int?
        let index: Int?
        let total: Int?
        let played: Int?
        let skipped: Int?
    }

    private struct Frame: Decodable {
        struct Reply: Decodable {
            struct Capability: Decodable {
                let name: String
                let supported: Bool
                let available: Bool
                let reason: String?
            }

            let protocol_version: Int?
            let voice: String?
            let advance: Bool?
            let action: String?
            let game_build: String?
            let pid: Int32?
            let capabilities: [Capability]?
            let topics: [String]?
            let play: Bool?
            let background: Bool?
            let album: AlbumRequest?
            let x: Double?
            let y: Double?
            let nav_version: Int?
            let arrival: String?
            let scene: String?
            let seq, ts: UInt64?
            let heading_deg, speed_mps, distance_m: Double?
            let confirmed, issued: Bool?
            let confirm: String?
            let key_up, observed, defeated, interrupted: Bool?
            let baseline_seq, submitted_ms: UInt64?
            let v: Int?
            let pages: [String]?
            let snapshot, status: String?
            let expires_ms: UInt64?
            let opened: String?
            let closed, page, reason: String?
            let menu_open: Bool?
            let regions: [String]?
            let mark_id: UInt32?
            let choices: [String]?
            let in_world: Bool?
            let state: Page?
            let foreground_verified, mini_map_active: Bool?
            let uptime_ms: UInt64?
            let map: MapScreenBounds?
            let mini: MapMaskProjection.MiniViewport?
            let ready: Bool?
            let name: String?
            let picked: Bool?
            let pickup_counts, pickup_observed: [String: Int]?
            let revision: String?
            let options: [Option]?
            let selection_pending: Bool?
            let completed: Bool?
            let avatar: FaritoneAvatar?
            let version, hz, scene_id, ttl_ms, matches: Int?
            let visible: Bool?
            let backend: String?
            let slots: [Int]?
            let evidence, identity, source: String?
            let matched, submitted, verified: Bool?
            let slot: Int?
        }

        struct State: Decodable {
            struct Position: Decodable { let x: Double; let y: Double }
            struct WorldPosition: Decodable { let y: Double }
            struct Camera: Decodable { let heading_deg: Double? }

            let in_world: Bool
            let scene: String?
            let motion: String?
            let jump_action: String?
            let map_position: Position?
            let position: WorldPosition?
            let camera: Camera?
        }

        struct Rejection: Decodable {
            struct Details: Decodable { let reason: String? }
            let code: String
            let message: String
            let details: Details?
        }

        let id: String?
        let result: Reply?
        let error: Rejection?
        let event: String?
        let seq: UInt64?
        let ts: Int64?
        let data: State?
        let uptime_ns: UInt64?
        let music: MusicHits?
        let avatar: FaritoneAvatar?

        private enum CodingKeys: CodingKey { case id, result, error, event, seq, ts, data, uptime_ns, request_id }

        init(from decoder: any Decoder) throws {
            let json = try decoder.container(keyedBy: CodingKeys.self)
            id = try json.decodeIfPresent(String.self, forKey: .id)
            result = try json.decodeIfPresent(Reply.self, forKey: .result)
            error = try json.decodeIfPresent(Rejection.self, forKey: .error)
            event = try json.decodeIfPresent(String.self, forKey: .event)
            seq = try json.decodeIfPresent(UInt64.self, forKey: .seq)
            ts = try json.decodeIfPresent(Int64.self, forKey: .ts)
            uptime_ns = try json.decodeIfPresent(UInt64.self, forKey: .uptime_ns)
            data = event == "player_state" ? try json.decode(State.self, forKey: .data) : nil
            avatar = event == "avatar_state" ? try json.decode(FaritoneAvatar.self, forKey: .data) : nil
            if event == "music_hits" {
                music = try json.decode(MusicHits.self, forKey: .data)
            } else {
                music = nil
            }
        }
    }

    private static let build = "7.2.0+1257"
    private static let maxFrame = 16_384
    private static let maxAge = Duration.milliseconds(250)
    private let socketPath: String
    private let token: String?
    private let decoder = JSONDecoder()
    private var descriptor: Int32 = -1
    private var buffer = Data()
    private var reader: Task<Void, Never>?
    private var failure: Failure?
    private var observation: Observation?
    private var clockOrigin: ContinuousClock.Instant?
    private var capabilities: [String: Frame.Reply.Capability] = [:]
    private var connectedPID: Int32?
    private var pending: (id: String, reply: Frame?)?
    private var pulse: (id: String, reply: Frame?)?
    private var pickupCursor: (rules: UInt64, revision: String)?
    private var musicSequence: UInt64 = 0
    private var musicBackground = false
    private var pendingBackground: (enabled: Bool, deadline: ContinuousClock.Instant)?
    private var viewPID: Int32?

    init(socketPath: String = NSHomeDirectory() + "/Library/Containers/io.playcover.PlayCover/Faritone/control.sock",
         token: String? = ProcessInfo.processInfo.environment["FARITONE_TOKEN"]) {
        self.socketPath = socketPath
        self.token = token
    }

    func start(expectedPID: Int32, requiresPickup: Bool = false, requiresRoute: Bool = false) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        do {
            let capabilities = try await negotiate(expectedPID: expectedPID, until: deadline)
            guard capabilities.contains("player.position"), capabilities.contains("player.camera") else {
                throw Failure(message: "Faritone 未提供路线坐标或镜头朝向。")
            }
            if requiresRoute && !capabilities.isSuperset(of: ["nav.measure", "nav.drive"]) {
                throw Failure(message: "当前 Faritone 缺少单目标导航（nav.measure / nav.drive），不会下发整条路线。")
            }
            if requiresPickup, !capabilities.isSuperset(of: ["pickup.native", "nav.pickup"]) {
                throw Failure(message: "沿途拾取需要新版 Faritone，请更新插件并重启原神。")
            }
            let subscription = try await request(id: "route", method: "subscribe",
                                                 params: ["topics": ["player_state"], "hz": 30], until: deadline)
            guard subscription.topics == ["player_state"] else {
                throw Failure(message: "Faritone 没有确认玩家状态订阅。")
            }
            reader = Task { await self.receiveUpdates() }
        } catch {
            close()
            throw error
        }
    }

    func startPickup(expectedPID: Int32) async throws {
        do {
            let capabilities = try await negotiate(expectedPID: expectedPID, until: .now + .seconds(3))
            guard capabilities.contains("pickup.native") else {
                throw Failure(message: "当前 Faritone 缺少原生拾取列表。")
            }
            reader = Task { await self.receiveUpdates() }
        } catch {
            close()
            throw error
        }
    }

    func connectControl(expectedPID: Int32, requiring methods: Set<String>) async throws -> Bool {
        do {
            let supported = try await negotiate(expectedPID: expectedPID, until: .now + .seconds(3))
            guard supported.isSuperset(of: methods) else { close(); return false }
            for method in methods where capabilities[method]?.available != true {
                throw Failure(message: "Faritone \(method) 暂不可用（\(capabilities[method]?.reason ?? "未知原因")）。")
            }
            reader = Task { await self.receiveUpdates() }
            return true
        } catch {
            close()
            throw error
        }
    }

    func pressSkill(milliseconds: Int, check: @escaping @MainActor @Sendable () throws -> Void) async throws {
        try await press("E", milliseconds: milliseconds, check: check)
    }

    /// 路线使用与战技相同的前台输入租约和抬键回执。
    enum RouteKey: String, Sendable {
        case jump = "Space", attack = "MouseLeft", gadget = "Z", left = "A", forward = "W", right = "D", back = "S"
    }

    func routeInput(_ key: RouteKey, milliseconds: Int = 85, check: @escaping @MainActor @Sendable () throws -> Void) async throws {
        try await press(key.rawValue, milliseconds: milliseconds, check: check)
    }

    private func press(_ key: String, milliseconds: Int, check: @escaping @MainActor @Sendable () throws -> Void) async throws {
        guard (1...3000).contains(milliseconds),
              let state = try await operation("combat.state", params: ["version": 1], check: check),
              state.version == 1, state.in_world == true, let sequence = state.seq, sequence > 0,
              state.ts != nil, state.observed != nil, state.defeated != true, state.interrupted != true else {
            throw Failure(message: "Faritone 当前场景或角色不允许按下 \(key)。")
        }
        if key == "MouseLeft", try currentMotion() != .gliding { throw Failure(message: "下落攻击前已离开滑翔状态。") }
        let timeout = milliseconds + 1000
        let result = try await operation("combat.action", params: ["version": 1, "key": key, "confirm": "input",
            "duration_ms": milliseconds, "timeout_ms": timeout], timeout: .milliseconds(timeout + 1000), check: check)
        guard result?.version == 1, result?.confirm == "input", result?.submitted == true,
              result?.key_up == true, result?.confirmed == nil, (result?.baseline_seq ?? 0) >= sequence,
              let submitted = result?.submitted_ms, submitted >= (state.ts ?? 0) else {
            throw Failure(message: "Faritone 未确认 \(key) 已按下并释放，停止执行。")
        }
    }

    func interactWithOption(named names: Set<String>, check: @escaping @MainActor @Sendable () throws -> Void) async throws -> Bool {
        var selectedName: String?
        var scene: Int?
        for _ in 0..<2 {
            let started = ContinuousClock.now
            guard let state = try await operation("gathering.get_state", params: ["v": 1, "include_options": true], check: check),
                  state.v == 1, state.ready == true, state.in_world == true, state.pages == ["InLevelMainPage"],
                  let currentScene = state.scene_id, scene == nil || scene == currentScene,
                  let snapshot = state.snapshot, UUID(uuidString: snapshot) != nil,
                  let timestamp = state.ts, let expiry = state.expires_ms, expiry > timestamp,
                  expiry - timestamp <= 200, ContinuousClock.now - started < .milliseconds(expiry - timestamp) else {
                throw Failure(message: "Faritone 采集场景或交互快照无效。")
            }
            scene = currentScene
            let options = state.options ?? []
            if options.isEmpty && selectedName == nil { return false }
            let matches = options.filter { names.contains($0.name) }
            guard matches.count == 1, let option = matches.first, UUID(uuidString: option.token) != nil,
                  selectedName == nil || (option.name == selectedName && option.selected) else {
                throw Failure(message: "Faritone 未确认唯一的目标交互项。")
            }
            let reply = try await operation("gathering.execute", params: ["v": 1, "op": "interact",
                "snapshot": snapshot, "token": option.token], check: check)
            guard reply?.v == 1 else { throw Failure(message: "Faritone 采集回执版本不符。") }
            if reply?.status == "queued" { return true }
            guard reply?.status == "selection_pending", selectedName == nil else { break }
            selectedName = option.name
            try await Task.sleep(for: .milliseconds(100))
        }
        throw Failure(message: "Faritone 仅调整了交互选择，未确认提交。")
    }

    func readPosition(expectedPID: Int32, scene: MapRouteScene) async throws -> MapPlayerPosition {
        guard scene == .teyvat else { throw Failure(message: "Faritone 当前仅支持提瓦特地图。") }
        defer { close() }
        try await start(expectedPID: expectedPID)
        return try await waitForPosition()
    }

    func waitForPosition() async throws -> MapPlayerPosition {
        let deadline = ContinuousClock.now + .seconds(3)
        while .now < deadline {
            if let sample = try latest() { return sample.position }
            try await Task.sleep(for: .milliseconds(30))
        }
        throw Failure(message: "Faritone 没有读到有效的提瓦特坐标及朝向，请确认已回到大世界。")
    }

    func existingLanding(at anchor: MapTeleportCatalog.Destination) async throws -> MapPlayerPosition? {
        guard anchor.landing != nil, capabilities["ui.revision"] != nil else { return nil }
        let start = ContinuousClock.now
        let deadline = start + .seconds(2)
        var state = try await pageState()
        while !state.ready, state.foreground_verified, state.page == "unknown", .now < deadline {
            try await Task.sleep(for: .milliseconds(120))
            state = try await pageState()
        }
        guard state.valid, state.page == "hud" else { return nil }
        var previous: Observation?
        while .now < deadline {
            try await Task.sleep(for: .milliseconds(55))
            guard let current = try latest(), current.sampledAt >= start else {
                previous = nil
                continue
            }
            guard anchor.matchesLanding(current.position, altitude: current.altitude) else { return nil }
            if let previous, current.sequence > previous.sequence, current.sampledAt > previous.sampledAt,
               current.sampledAt - previous.sampledAt <= Self.maxAge,
               current.position.distance(to: previous.position) < 0.25,
               let height = current.altitude, let lastHeight = previous.altitude, abs(height - lastHeight) < 0.25 {
                let after = try await pageState()
                guard after.valid, after.page == "hud", .now - current.sampledAt < Self.maxAge else { return nil }
                return current.position
            }
            previous = current
        }
        return nil
    }

    func isMapPage() async throws -> Bool {
        guard capabilities["ui.revision"] != nil else { return false }
        let state = try await pageState()
        return state.valid && state.page == "map"
    }

    func isPlayableHUD() async throws -> Bool {
        let state = try await pageState()
        return state.valid && state.page == "hud"
    }

    func openMap() async throws {
        if capabilities["ui.revision"] != nil {
            let state = try await pageState()
            if state.valid && state.page == "map" { return }
            try await changePage("map", opening: true, from: state)
            return
        }
        try await changePage("map", opening: true)
    }

    struct RegionMenu: Sendable {
        let names: [String]
        let revision: String
        let uptime: UInt64
        var open: Bool { !names.isEmpty }
    }

    func regionMenu() async throws -> RegionMenu? {
        guard capabilities["map.regions"] != nil, capabilities["map.select_region"] != nil else { return nil }
        let deadline = ContinuousClock.now + .seconds(5)
        var attempt = 0
        while .now < deadline {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(120)) }
            attempt += 1
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else { break }
            guard let reply = try await operation("map.regions", params: [:], timeout: min(remaining, .seconds(2))),
                  reply.version == 1, reply.page == "map", reply.foreground_verified == true,
                  reply.ready == true, let revision = reply.revision, UUID(uuidString: revision) != nil,
                  let uptime = reply.uptime_ms, Self.fresh(uptime), let names = reply.regions,
                  reply.menu_open == !names.isEmpty, names.count <= 48,
                  names.allSatisfy({ (1...64).contains($0.utf16.count) }) else { continue }
            Self.routeLog.info("区域列表读取第 \(attempt) 次成功，区域数 \(names.count)。")
            return RegionMenu(names: names, revision: revision, uptime: uptime)
        }
        throw Failure(message: "Faritone 无法确认大地图区域列表。")
    }

    func openRegionMenu() async throws -> RegionMenu? {
        guard capabilities["map.open_regions"] != nil, let menu = try await regionMenu() else { return nil }
        if menu.open { return menu }
        guard Self.fresh(menu.uptime) else { throw Failure(message: "地图区域入口读数已过期。") }
        if let reply = try await operation("map.open_regions", params: [
            "if_revision": menu.revision, "uptime_ms": menu.uptime
        ], timeout: .seconds(2)) {
            guard reply.version == 1, reply.ready == true, reply.issued == true,
                  reply.revision == menu.revision else { throw Failure(message: "Faritone 未确认打开地图区域列表。") }
        }
        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(120))
            guard let current = try await regionMenu(), current.revision == menu.revision else {
                throw Failure(message: "打开区域列表时地图页面已变化。")
            }
            if current.open { return current }
        }
        throw Failure(message: "地图区域菜单未展开。")
    }

    func selectRegion(_ aliases: [String], from menu: RegionMenu) async throws {
        let matches = menu.names.filter { aliases.contains($0) }
        guard matches.count == 1, let name = matches.first else {
            throw Failure(message: "地图区域列表中未找到唯一的「\(aliases.first ?? "目标区域")」。")
        }
        guard Self.fresh(menu.uptime),
              let reply = try await operation("map.select_region", params: ["name": name, "if_revision": menu.revision,
                                               "uptime_ms": menu.uptime], timeout: .seconds(5)),
              reply.version == 1, reply.ready == true, reply.issued == true, reply.name == name,
              reply.revision == menu.revision else { throw Failure(message: "Faritone 未确认选择「\(name)」。") }
        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(150))
            guard let current = try await regionMenu(), current.revision == menu.revision else {
                throw Failure(message: "选择「\(name)」时地图页面已变化。")
            }
            if !current.open {
                Self.routeLog.notice("已确认选择「\(name, privacy: .public)」后区域列表关闭。")
                return
            }
        }
        throw Failure(message: "选择「\(name)」后区域列表未关闭。")
    }

    func closeMapIfSupported() async throws -> Bool {
        guard capabilities["ui.close"] != nil else { return false }
        try await changePage("map", opening: false)
        return true
    }

    /// 先查当前位置的标记，找不到时切换一次区域。每个面板动作只提交一次。
    func selectTeleport(_ anchor: MapTeleportCatalog.Destination, target: MapRoutePoint, areas: [String],
                        check: @escaping @MainActor @Sendable () throws -> Void) async throws {
        guard let id = anchor.id, id > 0, capabilities["map.target"] != nil, capabilities["map.activate"] != nil,
              capabilities["ui.revision"] != nil else { throw Failure(message: "请更新支持地图标记核验的 Faritone 和传送点目录。", permanent: true) }
        let query: [String: Any] = ["mark_id": id, "x": target.x, "y": target.y]
        let names = MapTeleportLabels.aliases(for: anchor.type == "Goddess" ? [anchor.name, "七天神像"] : [anchor.name])
        try await check()
        try await openMap()
        guard let menu = try await regionMenu() else { throw Failure(message: "Faritone 无法核对地图区域。") }
        var switched = menu.open
        if menu.open { try await selectRegion(areas, from: menu) }
        var submitted = Set<String>()
        var missing = 0
        let deadline = ContinuousClock.now + .seconds(12)
        while .now < deadline {
            try await Task.sleep(for: .milliseconds(140))
            guard let read = try await operation("map.target", params: query, timeout: .seconds(2), check: check),
                  read.version == 1, read.page == "map", read.foreground_verified == true, read.revision == menu.revision,
                  let stamp = read.uptime_ms, Self.fresh(stamp) else { throw Failure(message: "地图页面或标记读数已失效。") }
            guard read.ready == true, read.mark_id == id, let action = read.status else { continue }
            if action == "different" { throw Failure(message: "当前传送面板与路线标记 \(id) 不符，请关闭面板后重试。") }
            if action == "missing" {
                missing += 1
                if submitted.isEmpty, missing >= 3, !switched, !areas.isEmpty, let next = try await openRegionMenu() {
                    guard next.revision == menu.revision else { throw Failure(message: "选区时大地图已变化。") }
                    try await selectRegion(areas, from: next)
                    switched = true
                }
                continue
            }
            guard ["select", "choose", "confirm"].contains(action) else { throw Failure(message: "未知的地图标记状态。") }
            if submitted.contains(action) || (action == "select" && !submitted.isEmpty) { continue }
            var params = query
            if action == "choose" {
                guard submitted.contains("select"), let choices = read.choices else { throw Failure(message: "请先关闭已有的地图候选列表。") }
                let matches = choices.filter { names.contains($0) }
                guard matches.count == 1, let match = matches.first else { throw Failure(message: "传送候选中无法唯一确认「\(anchor.name)」。") }
                params["name"] = match
            }
            params["action"] = action
            params["if_revision"] = menu.revision
            params["uptime_ms"] = stamp
            guard let receipt = try await operation("map.activate", params: params, timeout: .seconds(5), check: check),
                  receipt.version == 1, receipt.page == "map", receipt.foreground_verified == true, receipt.revision == menu.revision,
                  receipt.ready == true, receipt.mark_id == id, receipt.status == action, receipt.issued == true else {
                throw Failure(message: "Faritone 未确认标记 \(id) 的 \(action) 操作。")
            }
            Self.routeLog.notice("Faritone 地图标记 \(id) 已提交 \(action, privacy: .public)。")
            submitted.insert(action)
            if action == "confirm" { return }
        }
        throw Failure(message: "Faritone 未找到可传送的「\(anchor.name)」标记 \(id)，请核对地图层级、解锁状态和可见范围。")
    }

    private func pageState() async throws -> Page {
        guard capabilities["ui.state"] != nil, capabilities["ui.revision"] != nil,
              let reply = try await operation("ui.state", params: [:], timeout: .milliseconds(500)),
              let version = reply.version, let revision = reply.revision, let page = reply.page,
              let ready = reply.ready, let world = reply.in_world, let foreground = reply.foreground_verified,
              let uptime = reply.uptime_ms else { throw Failure(message: "Faritone 未提供完整的页面状态。") }
        return Page(version: version, revision: revision, page: page, ready: ready, in_world: world,
                    foreground_verified: foreground, uptime_ms: uptime, mini_map_active: reply.mini_map_active)
    }

    private func changePage(_ name: String, opening: Bool, from initial: Page? = nil) async throws {
        let method = opening ? "open_ui" : "ui.close"
        guard capabilities[opening ? "ui.open" : "ui.close"] != nil else {
            throw Failure(message: "Faritone 未提供页面操作 \(method)。")
        }
        var params = ["name": name]
        if capabilities["ui.revision"] != nil {
            let state = if let initial { initial } else { try await pageState() }
            guard state.valid, state.page == (opening ? "hud" : name) else {
                throw Failure(message: "Faritone 当前页面不符合切换条件。")
            }
            params["if_revision"] = state.revision
        }
        guard let reply = try await operation(method, params: params, timeout: .seconds(5)),
              opening ? reply.opened == name : (reply.closed == name && reply.in_world == true) else {
            throw Failure(message: "Faritone 未确认页面切换。")
        }
        if let revision = params["if_revision"] {
            guard reply.verified == true, let after = reply.state, after.valid,
                  after.page == (opening ? name : "hud"), after.revision != revision else {
                throw Failure(message: "Faritone 页面切换后读回不符。")
            }
        }
    }

    func toggleMap(expectedPID: Int32) async throws -> Bool {
        guard descriptor < 0 else { throw Failure(message: "地图操作需要独立连接。") }
        defer { close() }
        let deadline = ContinuousClock.now + .seconds(3)
        let capabilities = try await negotiate(expectedPID: expectedPID, until: deadline)
        guard capabilities.isSuperset(of: ["ui.state", "ui.open", "ui.close", "ui.revision"]) else {
            throw Failure(message: "请更新支持页面核验及关闭的 Faritone。")
        }
        reader = Task { await self.receiveUpdates() }
        let state = try await pageState()
        guard state.valid, state.page == "map" || state.page == "hud" else {
            throw Failure(message: "当前不是可操作的主界面或大地图，未切换页面。")
        }
        let opening = state.page == "hud"
        try await changePage("map", opening: opening, from: state)
        return opening
    }

    func mapView(expectedPID: Int32) async throws -> MapMaskProjection.NativeView? {
        do {
            if viewPID != expectedPID || descriptor < 0 {
                close()
                _ = try await negotiate(expectedPID: expectedPID, until: .now + .seconds(2))
                viewPID = expectedPID
                reader = Task { await self.receiveUpdates() }
            }
            if capabilities["ui.revision"] != nil {
                let state = try await pageState()
                guard state.valid, state.page == "map" || (state.page == "hud" && state.mini_map_active != false) else {
                    return .hidden
                }
            }
            guard capabilities["map.view"]?.available == true else { return nil }
            guard let reply = try await operation("map.view", params: [:], timeout: .milliseconds(450)) else { return .hidden }
            guard reply.ready == true else {
                if ["calibration", "geometry", "projection_unavailable"].contains(reply.reason) { return nil }
                return .hidden
            }
            let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1_000_000
            return MapMaskProjection.NativeView.validated(page: reply.page, map: reply.map, mini: reply.mini,
                                                         timestamp: reply.uptime_ms, now: now)
        } catch {
            close()
            throw error
        }
    }

    func requireTraversal(motion: Bool = false) throws {
        guard capabilities["nav.traverse"] != nil, capabilities["nav.pulse"] != nil else {
            throw Failure(message: "这条路线需要支持特殊移动的 Faritone，请更新插件并重启原神。")
        }
        if motion && capabilities["player.motion"] == nil {
            throw Failure(message: "这条路线需要读取角色运动状态，请更新 Faritone 并重启原神。")
        }
    }

    /// nav.traverse 正在占用命令通道时，直接读取同连接订阅的玩家帧。
    func currentMotion() throws -> Motion {
        guard let sample = try latest(), let motion = sample.motion else {
            throw Failure(message: "Faritone 未读到新鲜的角色运动状态。")
        }
        return motion
    }

    private(set) var arrivedByPickup = false

    private func acceptPickup(_ reply: Frame.Reply?, target: MapRoutePoint, params: [String: Any]) throws -> Bool {
        guard let reply, reply.arrival == "pickup" else { return false }
        guard let goal = params["pickup_goal"] as? [String: Int], !goal.isEmpty,
              let observed = reply.pickup_observed, let sent = reply.pickup_counts,
              goal.allSatisfy({ (observed[$0.key] ?? 0) >= $0.value && (sent[$0.key] ?? 0) >= (observed[$0.key] ?? 0) }),
              reply.nav_version == 1, reply.scene == "Level", reply.confirmed == false,
              (reply.seq ?? 0) > 0, (reply.ts ?? 0) > 0, let x = reply.x, let y = reply.y,
              let heading = reply.heading_deg, (0..<360).contains(heading),
              let distance = reply.distance_m, distance <= 4, abs(hypot(x-target.x, y-target.y) - distance) < 0.001 else {
            throw Failure(message: "采集数量或点位反馈无效。")
        }
        arrivedByPickup = true
        Self.routeLog.notice("当前点已满足指定拾取数量，结束本点微调。")
        return true
    }

    func navigate(to target: MapRoutePoint, radius: Double, faceOnly: Bool, traversal: Traversal? = nil,
                  pickupNames: [String] = [], check: @escaping @MainActor @Sendable () throws -> Void) async throws -> MapPlayerPosition {
        arrivedByPickup = false
        if traversal != nil { try requireTraversal() }
        let base: [String: Any] = ["nav_version": 1, "scene": "Level", "max_age_ms": 250]
        var params = base
        params["x"] = target.x
        params["y"] = target.y
        func position(_ reply: Frame.Reply?) throws -> MapPlayerPosition {
            guard let reply, reply.nav_version == 1, reply.scene == "Level", let seq = reply.seq, seq > 0,
                  reply.ts != nil, let x = reply.x, let y = reply.y, let heading = reply.heading_deg,
                  (0..<360).contains(heading), let distance = reply.distance_m,
                  abs(hypot(x - target.x, y - target.y) - distance) < 0.001, distance <= 500 else {
                throw Failure(message: "Faritone 单目标测量无效、缺少朝向或距离过远。")
            }
            return MapPlayerPosition(x: x, y: y, heading: heading, confidence: 1)
        }
        if traversal == nil && !faceOnly && capabilities["nav.approach"] != nil {
            return try await approach(to: target, radius: radius, pickupNames: pickupNames, check: check)
        }
        var reading = try await operation("nav.measure", params: params, check: check)
        var current = try position(reading)
        let distance = current.distance(to: target)
        let bearing = (current.bearing(to: target) + 360).truncatingRemainder(dividingBy: 360)
        let ground = traversal?.enterOnly == false && target.isGroundTravel
        let steer = (ground || traversal?.enterOnly == true) && capabilities["nav.traverse.steer"] != nil
        // 旧版直行只负责粗接近，不能把 4 米回执当成精确到达。
        let refine = ground && !steer && radius < 4
        if refine && capabilities["nav.approach"] == nil {
            throw Failure(message: "地面精确到点需要更新 Faritone 并重启原神。", permanent: true)
        }
        let driveRadius = refine ? 4.0 : radius
        // 闭环推进会边走边纠偏，起步转向无需按远处的 10 厘米圆计算。
        let aimRadius = steer ? max(4, driveRadius) : driveRadius
        let tolerance = faceOnly ? 2 : min(2, atan2(aimRadius, distance) * 90 / .pi)
        let difference = abs(MapRouteCalibration.angleDifference(bearing, current.heading))
        let canReach = difference <= 12 && distance * sin(difference * .pi / 180) <= aimRadius
        if faceOnly ? distance > 0.001 && difference > tolerance : distance > driveRadius && !canReach {
            let method: String
            if let turn = capabilities["nav.turn"], turn.reason != "E_DEPENDENCY" {
                method = "nav.turn"
            } else if capabilities["nav.face"]?.available == true {
                method = "nav.face"
            } else {
                throw Failure(message: "请更新 Faritone 并重启原神，或手动对准目标（\(Int(bearing.rounded()))°）后重试。")
            }
            var face = base
            face["heading_deg"] = bearing
            face["tolerance_deg"] = tolerance
            face["timeout_ms"] = 5000
            guard let reply = try await operation(method, params: face, timeout: .seconds(6), check: check),
                  reply.nav_version == 1, reply.confirmed == true, reply.issued != nil, let heading = reply.heading_deg,
                  (0..<360).contains(heading), abs(MapRouteCalibration.angleDifference(bearing, heading)) <= tolerance,
                  let sequence = reply.seq, sequence > (reading?.seq ?? 0), let timestamp = reply.ts, timestamp > (reading?.ts ?? 0) else {
                throw Failure(message: "Faritone 转向未确认。")
            }
            reading = try await operation("nav.measure", params: params, check: check)
            current = try position(reading)
            guard (reading?.seq ?? 0) >= sequence, (reading?.ts ?? 0) >= timestamp, (!faceOnly && current.distance(to: target) <= driveRadius) ||
                    abs(MapRouteCalibration.angleDifference(current.bearing(to: target), current.heading)) <= tolerance else {
                throw Failure(message: "Faritone 转向后复测偏离目标。")
            }
        }
        if faceOnly { return current }
        let timeout = steer && ground ? 120_000 : min(120_000, 5000 + Int(distance * 1000))
        let settleSpeed = steer && ground ? 0.05 : 0.25
        params["timeout_ms"] = timeout
        if !pickupNames.isEmpty { params["pickup_names"] = pickupNames }
        let goal = target.pickupGoal(allowed: pickupNames)
        if steer && ground && radius < 4 && !goal.isEmpty && capabilities["nav.pickup_goal"] != nil {
            params["pickup_goal"] = goal
        }
        params["radius_m"] = driveRadius
        params["max_step_m"] = 5.0
        params["settle_mps"] = settleSpeed
        if let traversal {
            if steer { params["steer"] = true }
            params["arrival"] = traversal.enterOnly ? "enter" : "settle"
            params["sprint_until_m"] = traversal.sprintUntil.map { $0 as Any } ?? NSNull()
        }
        let reply = try await operation(traversal == nil ? "nav.drive" : "nav.traverse", params: params,
                                        timeout: .milliseconds(timeout + 1000), check: check, traversal: traversal)
        let final = try position(reply)
        if (reply?.seq ?? 0) > (reading?.seq ?? 0), (reply?.ts ?? 0) > (reading?.ts ?? 0),
           try acceptPickup(reply, target: target, params: params) { return final }
        guard reply?.confirmed == true, reply?.issued != nil, let speed = reply?.speed_mps,
              reply?.arrival == (params["arrival"] as? String), speed.isFinite, speed >= 0,
              (traversal?.enterOnly == true || speed <= settleSpeed), final.distance(to: target) <= driveRadius,
              (reply?.seq ?? 0) > (reading?.seq ?? 0), (reply?.ts ?? 0) > (reading?.ts ?? 0) else {
            throw Failure(message: traversal?.enterOnly == true ? "Faritone 未确认进入途径点范围。" : "Faritone 未确认到达并停稳。")
        }
        if refine { return try await approach(to: target, radius: radius, pickupNames: pickupNames, check: check) }
        return final
    }

    /// nav.approach：插件内两级闭环——粗走近、停稳、原地转正、W 小碎步，停稳确认。
    private func approach(to target: MapRoutePoint, radius: Double, pickupNames: [String],
                          check: @escaping @MainActor @Sendable () throws -> Void) async throws -> MapPlayerPosition {
        var params: [String: Any] = ["nav_version": 1, "scene": "Level", "max_age_ms": 250,
                                     "x": target.x, "y": target.y, "radius_m": radius,
                                     "max_step_m": 5.0, "settle_mps": 0.05, "timeout_ms": 120000]
        if !pickupNames.isEmpty { params["pickup_names"] = pickupNames }
        let goal = target.pickupGoal(allowed: pickupNames)
        if radius < 4 && !goal.isEmpty && capabilities["nav.pickup_goal"] != nil { params["pickup_goal"] = goal }
        let reply = try await operation("nav.approach", params: params, timeout: .seconds(121), check: check)
        if try acceptPickup(reply, target: target, params: params), let x = reply?.x, let y = reply?.y, let heading = reply?.heading_deg {
            return MapPlayerPosition(x: x, y: y, heading: heading, confidence: 1)
        }
        guard let reply, reply.nav_version == 1, reply.scene == "Level", let seq = reply.seq, seq > 0,
              reply.ts != nil, let x = reply.x, let y = reply.y, let heading = reply.heading_deg,
              (0..<360).contains(heading), let distance = reply.distance_m,
              abs(hypot(x - target.x, y - target.y) - distance) < 0.001, distance <= 500,
              reply.confirmed == true, reply.issued != nil, let speed = reply.speed_mps,
              speed.isFinite, speed >= 0, speed <= 0.05, hypot(x - target.x, y - target.y) <= radius else {
            throw Failure(message: "Faritone 闭环接近未确认在目标范围内停稳。")
        }
        return MapPlayerPosition(x: x, y: y, heading: heading, confidence: 1)
    }

    func startMusic(expectedPID: Int32, album: AlbumRequest? = nil, background: Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        do {
            let capabilities = try await negotiate(expectedPID: expectedPID, until: deadline)
            guard capabilities.contains("music.play") else {
                throw Failure(message: "当前 Faritone 不支持进程内演奏，请更新插件。")
            }
            guard capabilities.contains("music.background") else {
                throw Failure(message: "请更新 Faritone 插件并重启原神，以便千音雅集遵循「后台运行」开关。")
            }
            var params: [String: Any] = ["topics": ["music_hits"], "play": true, "background": background]
            if let album {
                guard capabilities.contains("music.album") else {
                    throw Failure(message: "当前 Faritone 不支持原生专辑，请更新插件并重启原神。")
                }
                params["album"] = ["difficulty": album.difficulty, "canorus": album.canorus] as [String: Any]
            }
            let reply = try await request(id: "music", method: "subscribe", params: params, until: deadline)
            guard reply.topics == ["music_hits"], reply.play == true, reply.album == album, reply.background == background else {
                throw Failure(message: "Faritone 未确认千音雅集订阅。")
            }
            musicSequence = 0
            musicBackground = background
            pendingBackground = nil
        } catch {
            close()
            throw error
        }
    }

    func nextMusic(background: Bool) async throws -> MusicHits? {
        let deadline = ContinuousClock.now + .seconds(3)
        if pendingBackground == nil && musicBackground != background {
            try await send(id: "background", method: "music.background", params: ["enabled": background], until: deadline)
            pendingBackground = (background, deadline)
        }
        if let pendingBackground, .now >= pendingBackground.deadline {
            throw Failure(message: "等待 Faritone 确认后台运行设置超时。")
        }
        let frame = try await readFrame(until: pendingBackground?.deadline ?? deadline, retry: .milliseconds(10))
        if frame.id == "background" {
            guard let pending = pendingBackground, frame.error == nil, frame.result?.background == pending.enabled else {
                throw Failure(message: "Faritone 未确认后台运行设置，已停止演奏。")
            }
            musicBackground = pending.enabled
            pendingBackground = nil
            return nil
        }
        guard let hits = frame.music, let uptime = frame.uptime_ns, let sequence = frame.seq,
              sequence > 0, sequence - 1 == musicSequence else {
            throw Failure(message: "Faritone 千音雅集事件不连续，已停止演奏。")
        }
        musicSequence = sequence
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        guard now >= uptime, now - uptime <= 2_000_000_000 else { return nil }
        if hits.phase == .playing, hits.play_time_ms?.isFinite != true {
            throw Failure(message: "Faritone 返回了无效的演奏时间。")
        }
        return hits
    }

    private func negotiate(expectedPID: Int32, until deadline: ContinuousClock.Instant) async throws -> Set<String> {
        failure = nil
        try await openSocket(until: deadline)
        var hello: [String: Any] = ["protocol_version": 1, "game_build": Self.build]
        if let token { hello["token"] = token }
        let reply = try await request(id: "hello", method: "hello", params: hello, until: deadline)
        guard reply.protocol_version == 1, reply.game_build == Self.build else {
            throw Failure(message: "Faritone 的协议版本或游戏构建不兼容。")
        }
        guard reply.pid == expectedPID else {
            throw Failure(message: "Faritone 连接的是另一原神进程，请重新选择游戏窗口或重启中继。")
        }
        connectedPID = expectedPID
        capabilities.removeAll()
        for item in reply.capabilities ?? [] where item.supported { capabilities[item.name] = item }
        return Set(capabilities.keys)
    }

    func startInteractions(expectedPID: Int32) async throws -> Bool {
        let capabilities = try await negotiate(expectedPID: expectedPID, until: .now + .seconds(3))
        guard capabilities.contains("interaction.run") else {
            throw Failure(message: "请更新支持剧情、邀约和快速传送的 Faritone 插件并重启原神。")
        }
        return capabilities.contains("interaction.story")
    }

    func configureInteractions(_ rules: FaritoneInteractionRules) async throws {
        let data = try JSONEncoder().encode(rules)
        guard let params = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              try await request(id: "config", method: "interaction.configure", params: params,
                                until: .now + .seconds(3)).ready == true else {
            throw Failure(message: "Faritone 未确认剧情及快速传送配置。")
        }
    }

    func interact(teleport: Bool, voice: String, background: Bool) async throws -> FaritoneInteractionResult {
        let reply = try await request(id: "interaction", method: background ? "interaction.story" : "interaction.run", params: [
            "teleport": !background && teleport, "voice": voice, "uptime_ms": clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1_000_000
        ], until: .now + .seconds(2))
        return FaritoneInteractionResult(ready: reply.ready == true, voice: reply.voice ?? "", advance: reply.advance == true,
                                         action: reply.action, name: reply.name ?? "")
    }

    func latest() throws -> Observation? {
        if let failure { throw failure }
        guard let observation, ContinuousClock.now - observation.sampledAt < Self.maxAge else { return nil }
        return observation
    }

    func pickupOptions(wait: Bool, rules: UInt64) async throws -> [Option] {
        guard capabilities["pickup.native"] != nil else { throw Failure(message: "Faritone 缺少原生拾取列表。") }
        let watch = wait && capabilities["pickup.watch"] != nil
        var params: [String: Any] = [:]
        if watch, let cursor = pickupCursor, cursor.rules == rules { params["after"] = cursor.revision }
        pickupCursor = nil
        let reply = try await operation(watch ? "pickup.wait" : "pickup.list", params: params)
        guard reply?.ready == true, let options = reply?.options, let revision = reply?.revision else { return [] }
        pickupCursor = (rules, revision)
        return options
    }

    func take(_ option: Option, expectedPID: Int32) async throws -> Bool {
        guard connectedPID == expectedPID, UUID(uuidString: option.token) != nil else {
            throw Failure(message: "Faritone 拾取目标或令牌已失效。")
        }
        guard let reply = try await operation("pickup.take", params: ["token": option.token]), reply.ready == true else {
            pickupCursor = nil
            return false
        }
        if reply.selection_pending == true { return false }
        return reply.picked == true
    }

    private var avatarSequence: UInt64 = 0
    private var avatarStream = false
    private var avatarEvent: FaritoneAvatar?
    private var avatarToken: String?

    func connectAvatar(expectedPID: Int32, stream: Bool = false) async throws {
        if connectedPID == expectedPID, descriptor >= 0, failure == nil, avatarStream == stream { return }
        close()
        do {
            let features = try await negotiate(expectedPID: expectedPID, until: .now + .seconds(3))
            guard features.contains("avatar.state") else { throw Failure(message: "请更新 Faritone 角色状态插件并重启原神。") }
            if stream {
                guard features.contains("avatar.subscribe") else { throw Failure(message: "Faritone 缺少角色 v2 订阅。") }
                let reply = try await request(id: "watch", method: "avatar.subscribe", params: ["version": 2, "hz": 15],
                                              until: .now + .seconds(1))
                guard reply.version == 2, reply.hz == 15 else { throw Failure(message: "Faritone 角色订阅未确认。") }
                avatarStream = true
            }
            reader = Task { await self.receiveUpdates() }
        } catch {
            close()
            throw error
        }
    }

    func latestAvatar() throws -> FaritoneAvatar? {
        if let failure { throw failure }
        guard let avatarEvent, avatarEvent.valid(at: FaritoneAvatar.uptime) else { return nil }
        return avatarEvent
    }

    func requireHUDLabels() throws {
        guard capabilities["hud.labels"] != nil else { throw Failure(message: "请更新 Faritone 并重启原神以使用全队游戏内标签。") }
    }

    func showLabels(_ labels: [HUDLabel]) async throws -> String? {
        try requireHUDLabels()
        let slots = labels.map(\.slot)
        guard (1...4).contains(labels.count), Set(slots).count == labels.count,
              let event = try latestAvatar(), labels.allSatisfy({ label in
                  Self.fresh(label.uptime_ms) && event.scene_id == label.scene_id &&
                      event.members.contains { $0.slot == label.slot && $0.identity == label.identity }
              }) else { return nil }
        let data = try JSONEncoder().encode(["labels": labels])
        guard let params = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let reply = try await operation("hud.labels", params: params, timeout: .milliseconds(600)),
              reply.version == 1, let visible = reply.visible else { throw Failure(message: "游戏内标签回执无效。") }
        guard visible else { return nil }
        guard reply.slots == slots, let backend = reply.backend, ["ugui", "uikit", "mixed"].contains(backend) else {
            throw Failure(message: "全队标签未确认槽位或渲染方式。")
        }
        return backend
    }

    func clearLabel() async throws {
        guard let reply = try await operation("hud.clear", params: [:], timeout: .milliseconds(600)),
              reply.version == 1, reply.visible == false else { throw Failure(message: "游戏内标签未确认清除。") }
    }

    func avatarState() async throws -> FaritoneAvatar? {
        avatarToken = nil
        guard capabilities["avatar.state"] != nil else { throw Failure(message: "Faritone 缺少角色状态能力。") }
        guard let state = try await operation("avatar.state", params: [:], timeout: .milliseconds(600))?.avatar,
              state.version == 2, state.seq > avatarSequence else { throw Failure(message: "Faritone 角色状态版本或顺序异常。") }
        avatarSequence = state.seq
        guard state.ready else { return nil }
        guard state.valid(at: FaritoneAvatar.uptime) else { throw Failure(message: "Faritone 角色状态无效或过期。") }
        avatarToken = state.token
        return state
    }

    private func consumeToken(_ sample: FaritoneAvatar, method: String) throws -> String {
        guard capabilities[method] != nil, sample.active != nil, let token = sample.token,
              UUID(uuidString: token) != nil, token == avatarToken, sample.seq == avatarSequence else {
            throw Failure(message: "Faritone \(method) 缺少能力或当前连接的一次性令牌。")
        }
        avatarToken = nil
        return token
    }

    func activateFood(_ sample: FaritoneAvatar, checkedAgainst previous: FaritoneAvatar, revive: Bool) async throws -> Bool {
        guard sample.matchesFoodCheck(previous, revive: revive), let icon = sample.gadget?.icon else { return false }
        let token = try consumeToken(sample, method: "gadget.activate")
        let reply = try await operation("gadget.activate", params: ["version": 2, "token": token, "icon": icon])
        guard reply?.submitted == true, reply?.verified == nil, reply?.evidence == "input_released" else {
            throw Failure(message: "Faritone 未确认快捷道具按键释放。")
        }
        return true
    }

    func switchAvatar(_ slot: Int, in sample: FaritoneAvatar) async throws {
        guard (1...4).contains(slot), slot <= sample.members.count, sample.members[slot - 1].health.alive != false else {
            throw Failure(message: "Faritone 目标槽位不存在或已倒下。")
        }
        let token = try consumeToken(sample, method: "avatar.switch")
        let identity = sample.members[slot - 1].identity
        let reply = try await operation("avatar.switch", params: ["version": 2, "token": token, "slot": slot,
            "identity": identity, "timeout_ms": 1800])
        guard reply?.verified == true, reply?.slot == slot, reply?.identity == identity,
              reply?.scene_id == sample.scene_id, reply?.evidence == "matched_object_tag",
              reply?.submitted == true || sample.active_slot == slot,
              let timestamp = reply?.uptime_ms, timestamp >= sample.uptime_ms, Self.fresh(timestamp) else {
            throw Failure(message: "Faritone 未确认出战槽位 \(slot)。")
        }
    }

    func openParty() async throws {
        try await changePage("party", opening: true)
    }

    func verifyPartyLabel(_ name: String) async throws -> Bool {
        let reply = try await operation("party.verify", params: ["name": name])
        return reply?.version == 2 && reply?.ready == true && reply?.matched == true && reply?.matches == 1
            && reply?.source == "active_text" && reply?.ttl_ms == 250 && Self.fresh(reply?.uptime_ms)
    }

    private static func fresh(_ timestamp: UInt64?) -> Bool {
        let now = FaritoneAvatar.uptime
        guard let timestamp, now >= timestamp else { return false }
        return now - timestamp <= 250
    }

    /// 遥测读取任务按请求 ID 分发控制回执。
    private func operation(_ method: String, params: [String: Any], timeout: Duration = .seconds(3),
                           check: (@MainActor @Sendable () throws -> Void)? = nil, traversal: Traversal? = nil) async throws -> Frame.Reply? {
        guard descriptor >= 0, pending == nil else { throw Failure(message: "Faritone 控制连接未就绪。") }
        let id = UUID().uuidString
        pending = (id, nil)
        defer {
            if pending?.id == id {
                if pending?.reply == nil { close() }
                pending = nil
            }
        }
        let started = ContinuousClock.now
        let deadline = started + timeout
        try await check?()
        var nextCheck = ContinuousClock.now + .milliseconds(100)
        var nextFeedback = nextCheck
        var progress: Observation?
        // 小步逼近可能用数秒完成最后几十厘米，不能沿用粗走的 75 厘米门槛。
        let progressStep = min(0.75, (params["radius_m"] as? Double) ?? 0.75)
        try await send(id: id, method: method, params: params, until: deadline)
        while true {
            try Task.checkCancellation()
            guard pending?.id == id else { throw CancellationError() }
            if let reply = pending?.reply {
                if method.hasPrefix("map."), ContinuousClock.now - started >= .milliseconds(400) {
                    let elapsed = (ContinuousClock.now - started) / .milliseconds(1)
                    Self.routeLog.notice("\(method, privacy: .public) 回执耗时 \(elapsed) ms。")
                }
                if let error = reply.error {
                    if method == "map.regions", error.code == "E_TIMEOUT" {
                        Self.routeLog.notice("区域列表只读请求在游戏队列中过期，重新获取。")
                        return nil
                    }
                    if error.code == "E_NOT_IN_WORLD", !method.hasPrefix("nav.") { return nil }
                    if (method == "pickup.wait" || method == "pickup.take"), error.code == "E_BUSY" { return nil }
                    throw Failure(message: "Faritone \(method)（\(error.code)）：\(error.details?.reason ?? error.message)")
                }
                try await check?()
                if let names = params["pickup_names"] as? [String], let counts = reply.result?.pickup_counts {
                    for name in names {
                        if let count = counts[name], count > 0 {
                            Self.routeLog.notice("沿途拾取 · \(name, privacy: .public) 已发送 \(count) 次拾取输入。")
                        }
                    }
                }
                return reply.result
            }
            if let failure { throw failure }
            if .now >= deadline {
                if method == "map.open_regions" || method == "map.regions" {
                    Self.routeLog.notice("\(method, privacy: .public) 回执超时，丢弃旧请求编号并复查菜单，不重复操作。")
                    pending = nil
                    return nil
                }
                throw Failure(message: "等待 Faritone \(method) 响应超时。")
            }
            if .now >= nextCheck {
                try await check?()
                nextCheck = .now + .milliseconds(100)
            }
            if let traversal, .now >= nextFeedback {
                guard let sample = try latest() else { throw Failure(message: "特殊移动期间定位已失效。") }
                if let previous = progress, previous.position.distance(to: sample.position) < progressStep,
                   abs((previous.altitude ?? 0) - (sample.altitude ?? 0)) < 0.75 {
                    if sample.sampledAt - previous.sampledAt >= .seconds(5) {
                        throw Failure(message: "特殊移动连续 5 秒没有有效位移，已停止。")
                    }
                } else {
                    progress = sample
                }
                let sampledAt = FaritoneAvatar.uptime
                let key = try await traversal.feedback(sample.position)
                try await check?()
                guard pending?.id == id, pending?.reply == nil else { continue }
                if let key {
                    guard ContinuousClock.now - sample.sampledAt < .milliseconds(250) else {
                        throw Failure(message: "特殊移动观测已过期，停止输入。")
                    }
                    try await sendPulse(key, request: id, sampledAt: sampledAt, deadline: deadline)
                }
                nextFeedback = .now + .milliseconds(80)
            }
            try await delay(until: nil)
        }
    }

    private func sendPulse(_ key: Traversal.Pulse, request: String, sampledAt: UInt64, deadline: ContinuousClock.Instant) async throws {
        let id = UUID().uuidString
        let until = min(deadline, .now + .milliseconds(500))
        pulse = (id, nil)
        defer { if pulse?.id == id { pulse = nil } }
        try await send(id: id, method: "nav.pulse", params: ["nav_version": 1, "request_id": request,
                       "key": key.rawValue, "duration_ms": 70, "uptime_ms": sampledAt], until: until)
        while pending?.id == request && pending?.reply == nil {
            try Task.checkCancellation()
            if let failure { throw failure }
            if let reply = pulse?.reply {
                guard reply.error == nil, reply.result?.nav_version == 1, reply.result?.issued == true else {
                    throw Failure(message: "Faritone 未确认移动中的 \(key.rawValue) 输入。")
                }
                return
            }
            try await delay(until: until)
        }
    }

    func close() {
        pending = nil
        pulse = nil
        connectedPID = nil
        capabilities.removeAll()
        clockOrigin = nil
        viewPID = nil
        avatarStream = false
        avatarEvent = nil
        avatarToken = nil
        avatarSequence = 0
        reader?.cancel()
        reader = nil
        closeSocket()
        pickupCursor = nil
    }

    private func closeSocket() {
        if descriptor >= 0 { Darwin.close(descriptor) }
        descriptor = -1
        observation = nil
        buffer.removeAll()
    }

    private func openSocket(until deadline: ContinuousClock.Instant) async throws {
        var address = sockaddr_un()
        let path = Array(socketPath.utf8CString)
        guard path.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            throw Failure(message: "Faritone 控制套接字路径过长。")
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { destination in
            path.withUnsafeBytes { destination.copyBytes(from: $0) }
        }
        descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0, fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0 else {
            throw Failure(message: "无法创建 Faritone 本机连接。")
        }
        var suppressSignal: Int32 = 1
        guard setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &suppressSignal, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            throw Failure(message: "无法设置 Faritone 套接字。")
        }
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if connected != 0 {
            guard errno == EINPROGRESS else {
                throw Failure(message: "无法连接 Faritone。请确认插件与本机中继正在运行。")
            }
            var pending = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
            while Darwin.poll(&pending, 1, 0) == 0 { try await delay(until: deadline) }
            var error: Int32 = 0
            var size = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &error, &size) == 0, error == 0 else {
                throw Failure(message: "无法连接 Faritone。请确认插件与本机中继正在运行。")
            }
        }
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(descriptor, &uid, &gid) == 0, uid == geteuid() else {
            throw Failure(message: "Faritone 本机连接的用户身份不匹配。")
        }
    }

    private func request(id: String, method: String, params: [String: Any],
                         until deadline: ContinuousClock.Instant) async throws -> Frame.Reply {
        try await send(id: id, method: method, params: params, until: deadline)
        let frame = try await readFrame(until: deadline)
        guard frame.id == id else { throw Failure(message: "Faritone 响应与请求不匹配。") }
        if let error = frame.error {
            throw Failure(message: "Faritone 拒绝连接或订阅（\(error.code)）：\(error.message)")
        }
        guard let reply = frame.result else { throw Failure(message: "Faritone 响应缺少结果。") }
        return reply
    }

    private func send(id: String, method: String, params: [String: Any],
                      until deadline: ContinuousClock.Instant) async throws {
        var bytes = try JSONSerialization.data(withJSONObject: ["id": id, "method": method, "params": params])
        guard bytes.count <= Self.maxFrame else { throw Failure(message: "Faritone 请求超出单帧大小限制。") }
        bytes.append(10)
        var sent = 0
        while sent < bytes.count {
            try Task.checkCancellation()
            let count = bytes.withUnsafeBytes { Darwin.send(descriptor, $0.baseAddress! + sent, bytes.count - sent, 0) }
            if count > 0 {
                sent += count
            } else if count < 0 && (errno == EAGAIN || errno == EINTR) {
                try await delay(until: deadline)
            } else {
                throw Failure(message: "发送 Faritone 连接请求失败。")
            }
        }
    }

    private func readFrame(until deadline: ContinuousClock.Instant? = nil, retry: Duration = .milliseconds(10)) async throws -> Frame {
        while true {
            try Task.checkCancellation()
            if let end = buffer.firstIndex(of: 10) {
                guard buffer.distance(from: buffer.startIndex, to: end) <= Self.maxFrame else {
                    throw Failure(message: "Faritone 发送了过长的遥测数据。")
                }
                let line = buffer.prefix(upTo: end)
                buffer.removeFirst(line.count + 1)
                guard let frame = try? decoder.decode(Frame.self, from: line) else {
                    throw Failure(message: "Faritone 返回了无法解析的 JSONL 数据。")
                }
                return frame
            }
            guard buffer.count <= Self.maxFrame else { throw Failure(message: "Faritone 发送了过长的遥测数据。") }
            var bytes = [UInt8](repeating: 0, count: 4_096)
            let count = bytes.withUnsafeMutableBytes { Darwin.recv(descriptor, $0.baseAddress, $0.count, 0) }
            if count > 0 {
                buffer.append(contentsOf: bytes.prefix(count))
            } else if count < 0 && (errno == EAGAIN || errno == EINTR) {
                try await delay(until: deadline, retry: retry)
            } else {
                throw Failure(message: "Faritone 遥测连接已断开，请确认插件和中继后重新启动任务。")
            }
        }
    }

    private func delay(until deadline: ContinuousClock.Instant?, retry: Duration = .milliseconds(10)) async throws {
        if let deadline, ContinuousClock.now >= deadline { throw Failure(message: "等待 Faritone 连接响应超时。") }
        try await Task.sleep(for: retry)
    }

    private func receiveUpdates() async {
        var lastSequence: UInt64?
        do {
            while !Task.isCancelled {
                let frame = try await readFrame(until: avatarStream ? .now + .seconds(1) : nil)
                if let id = frame.id {
                    if id == pending?.id { pending?.reply = frame }
                    if id == pulse?.id { pulse?.reply = frame }
                    continue
                }
                if avatarStream, let event = frame.avatar {
                    guard event.version == 2, event.token == nil, frame.seq == event.seq,
                          event.seq > (avatarEvent?.seq ?? 0), event.uptime_ms >= (avatarEvent?.uptime_ms ?? 0) else {
                        throw Failure(message: "Faritone 角色事件版本或顺序异常。")
                    }
                    avatarEvent = event
                    continue
                }
                guard frame.event == "player_state", let state = frame.data,
                      let sequence = frame.seq, let timestamp = frame.ts, timestamp >= 0 else {
                    throw Failure(message: "Faritone 玩家状态事件缺少必要字段。")
                }
                if let lastSequence, sequence <= lastSequence { continue }
                lastSequence = sequence
                guard state.in_world, state.scene == "Level", let point = state.map_position,
                      let heading = state.camera?.heading_deg, point.x.isFinite, point.y.isFinite,
                      (0..<360).contains(heading) else {
                    observation = nil
                    continue
                }
                let elapsed = Duration.milliseconds(timestamp)
                let origin = ContinuousClock.now - elapsed
                clockOrigin = min(clockOrigin ?? origin, origin)
                observation = Observation(position: MapPlayerPosition(x: point.x, y: point.y, heading: heading, confidence: 1),
                                          altitude: state.position?.y, motion: Motion(state.motion, jumpAction: state.jump_action),
                                          sampledAt: (clockOrigin ?? origin) + elapsed, sequence: sequence)
            }
        } catch is CancellationError {
            return
        } catch {
            failure = Failure(message: error.localizedDescription)
            closeSocket()
        }
    }
}
