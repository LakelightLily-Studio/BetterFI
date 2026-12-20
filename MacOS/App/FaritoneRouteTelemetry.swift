import AppKit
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

    /// Faritone 战斗 v1 的同帧原生快照。未知字段保持为 nil，不能把未知当作脱战。
    struct CombatState: Sendable {
        let sequence: UInt64
        let timestamp: UInt64
        let engaged: Bool?
        let targetYawError: Double?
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
            let engaged, target_present: Bool?
            struct Target: Decodable {
                let id: String
                let yaw_error_deg: Double?
            }
            let target: Target?
            let motion: String?
            let observed_ms: UInt64?
            let epoch, actor_id: String?
            let baseline_seq, submitted_ms: UInt64?
            let v: Int?
            let pages: [String]?
            let snapshot, status: String?
            /// 只有原生钓鱼查询包含阶段和控件。
            let fishing: FaritoneFishing?
            let entities: [FaritonePondFish]?
            let camera: State.Camera?
            /// ui.inspect 仅用于核对 7.3 主界面的钓鱼动作栏。
            let children: [FishingHUDNode]?
            let truncated: Bool?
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
            /// 自由演奏回执中的完整和弦。
            let keys: String?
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

    /// 按选中的游戏进程协商。离线宿主没有游戏包，使用当前构建。
    private static func gameBuild(pid: Int32) throws -> String {
        guard let url = NSRunningApplication(processIdentifier: pid)?.bundleURL,
              let bundle = Bundle(url: url), bundle.bundleIdentifier == "com.miHoYo.Yuanshen",
              let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let number = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String else {
            return "7.3.0+1277"
        }
        let build = version + "+" + number
        guard ["7.3.0+1277", "7.2.0+1257"].contains(build) else {
            throw Failure(message: "当前 Faritone 不支持原神构建 \(build)。")
        }
        return build
    }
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
            let deadline = ContinuousClock.now + .seconds(3)
            var supported = try await negotiate(expectedPID: expectedPID, until: deadline)
            // 从实时拾取切换到钓鱼或战斗时，插件可能还没处理完上一连接的释放。
            // 只重试握手，执行交互后绝不重发。
            let inputs = methods.intersection(["gathering.execute", "gathering.fishing_press", "combat.action"])
            while supported.isSuperset(of: methods), inputs.contains(where: { capabilities[$0]?.reason == "E_BUSY" }),
                  .now + .milliseconds(300) < deadline {
                close()
                try await Task.sleep(for: .milliseconds(150))
                supported = try await negotiate(expectedPID: expectedPID, until: deadline)
            }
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

    /// 国服乐器的快捷栏图标名。绮筵之鼓复用 220051，未知档案只能手动装备。
    private static let instrumentIcons = ["风物之诗琴": 220025, "镜花之琴": 220044, "老旧的诗琴": 220066,
                                          "绮筵之鼓": 220051, "晚风圆号": 220097, "聚聚鼓": 220111,
                                          "悠可琴": 220112, "余音": 220116, "跃律琴": 220117, "谐律键琴": 220129]

    /// 背包一次只提交一个动作。每次等待下一状态，失败时绝不补点或点击卸下。
    func equipInstrument(_ name: String, check: @escaping @MainActor @Sendable () throws -> Void) async throws {
        guard let item = Self.instrumentIcons[name], capabilities["instrument.bag"]?.available == true else {
            throw MapRouteError("无法自动装备「\(name)」，请手动打开乐器，关闭自动换装后播放。")
        }
        let icon = "UI_ItemIcon_\(item)"
        try await check()
        var initial = try await pageState()
        var scene: Int?
        // 通用页面接口将乐器页标为 unknown，必须由专用接口确认后才能退出。
        let leavingInstrument = initial.page == "unknown"
        if leavingInstrument {
            guard let state = try await operation("instrument.bag", params: ["name": name, "action": "status"], check: check),
                  state.status == "playing", state.name == name, let id = state.scene_id, id != 0 else {
                throw MapRouteError("未确认当前乐器页，请从大世界或背包启动。")
            }
            scene = id
            let reply = try await operation("instrument.bag", params: ["name": name, "action": "leave", "scene_id": id], check: check)
            guard reply?.submitted == true, reply?.name == name, reply?.action == "leave" else {
                throw MapRouteError("退出乐器页的回执无效，未重复操作。")
            }
            for _ in 0..<25 {
                try await Task.sleep(for: .milliseconds(160))
                try await check()
                initial = try await pageState()
                if initial.valid { break }
            }
            guard initial.valid, initial.page == "hud" else { throw MapRouteError("退出乐器后未确认返回大世界。") }
        }
        guard initial.valid, ["hud", "bag"].contains(initial.page) else {
            throw MapRouteError("自动换装请从大世界、背包或乐器页启动。")
        }
        if initial.page == "hud" {
            try await check()
            // 同一乐器无需进背包。此处快照仅作判断，实际按键前再取一次最新令牌。
            if let snapshot = try await avatarState(), let id = snapshot.scene_id {
                guard scene == nil || scene == id else { throw MapRouteError("场景已变化，停止换装。") }
                scene = id
                if snapshot.gadget?.icon == icon {
                    return try await activateEquippedInstrument(name, icon: icon, scene: id, recovering: leavingInstrument, check: check)
                }
            }
            try await check()
            try await changePage("bag", opening: true, from: initial)
        }
        var sent = Set<String>()
        var returnedToWorld = false
        let deadline = ContinuousClock.now + .seconds(8)
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(200))
            // 替换成功后游戏可能自行关闭背包。转场期间只读页面，不能再点返回或重复装备。
            if sent.contains("equip") {
                try await check()
                let page = try await pageState()
                guard page.valid else { continue }
                if page.page == "hud" {
                    returnedToWorld = true
                    break
                }
                guard page.page == "bag" else { throw MapRouteError("装备后页面已改变，未使用道具。") }
            }
            let status: Frame.Reply?
            do {
                status = try await operation("instrument.bag", params: ["name": name, "action": "status"], check: check)
            } catch let error as Failure where sent.contains("equip") && error.message.contains("E_NOT_READY") {
                // 在页面快照和状态请求之间背包也可能消失，下一轮重新核对页面。
                continue
            }
            guard let frame = status, frame.name == name, let current = frame.scene_id, current != 0, scene == nil || scene == current else {
                throw MapRouteError("背包或场景已变化，停止换装。")
            }
            scene = current
            let action: String
            switch frame.status {
            case "other_tab": action = "tab"
            case "select": action = "select"
            case "replace": action = "equip"
            case "equipped": action = "close"
            case "loading": continue
            default: throw MapRouteError("未识别乐器装备状态。")
            }
            if sent.contains(action) { continue }
            guard !sent.contains("equip") || action == "close",
                  !sent.contains("select") || action != "tab" else { throw MapRouteError("选中的乐器已改变，未继续操作。") }
            let reply = try await operation("instrument.bag", params: ["name": name, "action": action, "scene_id": current], check: check)
            guard reply?.submitted == true, reply?.name == name, reply?.action == action else {
                throw MapRouteError("乐器换装回执无效，未重复操作。")
            }
            sent.insert(action)
            if action == "close" { break }
        }
        guard returnedToWorld || sent.contains("close"), let scene else {
            if sent.contains("equip") { throw MapRouteError("已请求装备「\(name)」，但按钮没有变为「卸下」，未重复点击。") }
            if sent.contains("select") { throw MapRouteError("背包未选中「\(name)」。请手动选中该乐器后重试。") }
            throw MapRouteError("未确认已装备「\(name)」，请检查背包小道具页。")
        }
        try await activateEquippedInstrument(name, icon: icon, scene: scene, recovering: leavingInstrument, check: check)
    }

    /// 离开演奏页后，背包可能先于快捷键恢复。仅在大世界持续不变时允许再次尝试。
    private func activateEquippedInstrument(_ name: String, icon: String, scene: Int, recovering: Bool,
                                            check: @escaping @MainActor @Sendable () throws -> Void) async throws {
        if recovering {
            try await Task.sleep(for: .seconds(1))
            try await check()
        }
        var lastIcon: String?
        var previousRevision: String?
        var attempts = 0
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(180))
            try await check()
            let page = try await pageState()
            if let previousRevision, !page.valid || page.page != "hud" || page.revision != previousRevision {
                throw MapRouteError("使用乐器后页面已变化，未再次按 Z。")
            }
            guard page.valid, page.page == "hud", let sample = try await avatarState() else { continue }
            guard sample.scene_id == scene else { throw MapRouteError("场景已变化，停止使用乐器。") }
            lastIcon = sample.gadget?.icon
            guard sample.gadget?.key_z == true, lastIcon == icon else {
                if attempts > 0 { throw MapRouteError("乐器或快捷键已改变，未再次按 Z。") }
                continue
            }
            // 旧插件的 usable 可能为空。每次都取新快照和一次性令牌，不重发旧请求。
            guard sample.gadget?.usable != false, sample.token != nil else { continue }
            let token = try consumeToken(sample, method: "gadget.activate")
            let reply = try await operation("gadget.activate", params: ["version": 2, "token": token, "icon": icon], check: check)
            guard reply?.submitted == true, reply?.evidence == "input_released" else {
                throw MapRouteError("未确认乐器快捷键已释放。")
            }
            attempts += 1
            previousRevision = page.revision
            Self.routeLog.notice("使用乐器 \(name, privacy: .public)，第 \(attempts) 次 Z 已释放。")
            // 只有连续 12 次都看到唯一的大世界页才补按。转场、弹窗或不完整的树只等待，不再输入。
            var unchanged = true
            for frame in 1...20 {
                try await Task.sleep(for: .milliseconds(150))
                let root = try await operation("ui.inspect", params: ["path": [Int]()], check: check)
                let pages = root?.ready == true && root?.truncated != true ? root?.children?.map(\.name) : nil
                if pages == ["InLevelInstrumentPage"] { return }
                if pages != ["InLevelMainPage"] { unchanged = false }
                if frame == 12 && attempts < 3 && unchanged { break }
            }
            if !unchanged || attempts == 3 { break }
        }
        if attempts > 0 { throw MapRouteError("已尝试使用「\(name)」\(attempts) 次，未确认进入演奏页。") }
        if lastIcon == "UI_Icon_Switch_QU" { throw MapRouteError("快捷栏只显示通用切换图标，无法确认目标乐器，未按 Z。") }
        if lastIcon == icon { throw MapRouteError("「\(name)」的 Z 键尚不可用，未使用道具。") }
        throw MapRouteError("未在快捷栏核对到「\(name)」和 Z 键，未使用道具。")
    }

    /// 单独的显示接口。跟弹不允许回退到自动演奏输入。
    func instrumentGuide(_ keys: String, check: @escaping @MainActor @Sendable () throws -> Void) async throws {
        do {
            let reply = try await operation("instrument.guide", params: ["keys": keys], timeout: .milliseconds(500), check: check)
            guard reply?.submitted == true, reply?.keys == keys else { throw MapRouteError("琴键提示回执不一致。") }
        } catch let error as Failure where error.message.contains("E_NOT_READY") {
            throw MapRouteError("当前页面无法显示琴键提示。请打开支持引导的自由演奏页，保持原神前台。")
        }
    }

    /// 插件按游戏帧核验乐器页和焦点，不向通用键盘接口回退。
    func instrumentKeys(_ keys: String, background: Bool = false, check: @escaping @MainActor @Sendable () throws -> Void) async throws {
        var params: [String: Any] = ["keys": keys]
        if background {
            guard capabilities["instrument.background"]?.available == true else {
                throw MapRouteError("当前插件不支持后台演奏，请更新 Faritone 或切换到前台。")
            }
            params["background"] = true
        }
        let reply = try await operation("instrument.keys", params: params, timeout: .milliseconds(450), check: check)
        guard reply?.submitted == true, reply?.keys == keys, (reply?.background ?? false) == background else {
            throw MapRouteError("乐器按键回执不一致，演奏已停止。")
        }
    }

    func pressSkill(milliseconds: Int, check: @escaping @MainActor @Sendable () throws -> Void) async throws {
        try await press("E", milliseconds: milliseconds, check: check)
    }

    /// 读取一次 Faritone 战斗快照，不捕获游戏画面。
    func combatState() async throws -> CombatState {
        let start = ContinuousClock.now
        guard capabilities["combat.state"]?.available == true,
              let reply = try await operation("combat.state", params: ["version": 1]),
              reply.version == 1, let sequence = reply.seq, sequence > 0,
              let timestamp = reply.ts, reply.in_world == true, let observed = reply.observed,
              reply.defeated != true, reply.interrupted != true, .now - start < .milliseconds(250) else {
            throw Failure(message: "Faritone 战斗状态失效、角色倒下或操作受阻。")
        }
        if observed {
            guard reply.reason == nil, let begin = reply.observed_ms, let end = reply.expires_ms,
                  begin <= timestamp, timestamp < end, end - begin <= 250,
                  .now - start < .milliseconds(end - timestamp),
                  let actor = reply.actor_id, let epoch = reply.epoch,
                  (UInt64(actor) ?? 0) > 0, (UInt64(epoch) ?? 0) > 0 else {
                throw Failure(message: "Faritone 战斗观测过期或身份无效。")
            }
        }
        let yaw = observed && reply.target_present == true ? reply.target?.yaw_error_deg : nil
        return CombatState(sequence: sequence, timestamp: timestamp, engaged: observed ? reply.engaged : nil,
                           targetYawError: yaw.flatMap { (-180...180).contains($0) ? $0 : nil })
    }

    /// 原生运动和镜头来自玩家数据，目标偏角来自战斗快照。
    func combatMotion(turn: Double?, check: @escaping @MainActor @Sendable () throws -> Void) async throws -> Motion? {
        guard let player = try await operation("get_player_state", params: [:], check: check),
              player.in_world == true else { throw Failure(message: "已离开可操作场景。") }
        let motion = Motion(player.motion)
        if motion != .swimming, let turn, abs(turn) > 5, let heading = player.camera?.heading_deg,
           capabilities["nav.turn"]?.available == true {
            let goal = (heading + turn + 360).truncatingRemainder(dividingBy: 360)
            let params: [String: Any] = ["nav_version": 1, "scene": "Level", "max_age_ms": 200,
                                         "heading_deg": goal, "tolerance_deg": 2, "timeout_ms": 2500]
            guard let result = try await operation("nav.turn", params: params, timeout: .seconds(4), check: check),
                  result.nav_version == 1, result.confirmed == true, let actual = result.heading_deg,
                  abs(MapRouteCalibration.angleDifference(goal, actual)) <= 2 else {
                throw Failure(message: "Faritone 未确认战斗转向。")
            }
        }
        return motion
    }

    /// 普攻和下落攻击的前提不同，路线专用的滑翔检查仍保留在 press 中。
    func combatInput(_ key: String, milliseconds: Int,
                     check: @escaping @MainActor @Sendable () throws -> Void) async throws {
        guard capabilities["combat.action"]?.available == true, (1...3000).contains(milliseconds),
              ["E", "Q", "MouseLeft", "MouseMiddle", "MouseRight", "Space", "ShiftLeft", "W", "A", "S", "D", "Z"].contains(key)
        else { throw Failure(message: "Faritone 不支持该战斗输入或按住时长。") }
        let state = try await combatState()
        try await submitKey(key, milliseconds: milliseconds, sequence: state.sequence, timestamp: state.timestamp, check: check)
    }

    /// 一个组合只跨越一对 down/up。连接异常或取消时由插件归还整个租约。
    func combatChord(_ key: String, pulses: [MapCombatCommands.Pulse],
                     check: @escaping @MainActor @Sendable () throws -> Void) async throws {
        guard capabilities["input.keyboard"]?.available == true else {
            throw Failure(message: "Faritone 组合按键暂不可用。")
        }
        _ = try await combatState()
        var steps: [[String: Any]] = [["method": "input.key", "key": key, "action": "down", "duration_ms": 3000]]
        for pulse in pulses {
            switch pulse {
            case .wait(let duration):
                steps.append(["method": "wait", "duration_ms": max(1, Int((duration / .milliseconds(1)).rounded()))])
            case .press(let button, let duration):
                steps.append(["method": "input.key", "key": button, "action": "press",
                              "duration_ms": max(1, Int((duration / .milliseconds(1)).rounded()))])
            }
        }
        steps.append(["method": "input.key", "key": key, "action": "up"])
        let reply = try await operation("input.combo", params: ["steps": steps], check: check)
        guard reply?.completed == true else { throw Failure(message: "Faritone 组合按键未完成。") }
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
        try await submitKey(key, milliseconds: milliseconds, sequence: sequence, timestamp: state.ts ?? 0, check: check)
    }

    /// 共用插件的前台按键租约和松键回执，各入口分别核验动作前提。
    private func submitKey(_ key: String, milliseconds: Int, sequence: UInt64, timestamp: UInt64,
                           check: @escaping @MainActor @Sendable () throws -> Void) async throws {
        let timeout = milliseconds + 1000
        let result = try await operation("combat.action", params: ["version": 1, "key": key, "confirm": "input",
            "duration_ms": milliseconds, "timeout_ms": timeout], timeout: .milliseconds(timeout + 1000), check: check)
        guard result?.version == 1, result?.confirm == "input", result?.submitted == true,
              result?.key_up == true, result?.confirmed == nil, (result?.baseline_seq ?? 0) >= sequence,
              let submitted = result?.submitted_ms, submitted >= timestamp else {
            throw Failure(message: "Faritone 未确认 \(key) 已按下并释放，停止执行。")
        }
    }

    /// 7.3 钓鱼和大世界共用 InLevelMainPage。沿活动节点名查找，不依赖固定索引。
    private func fishingHUD(check: @escaping @MainActor @Sendable () throws -> Void) async throws -> FaritoneFishing.Phase {
        func rows(_ path: [Int]) async throws -> [FishingHUDNode]? {
            guard let reply = try await operation("ui.inspect", params: ["path": path], check: check),
                  reply.ready == true, reply.truncated != true, path.isEmpty || reply.page == "InLevelMainPage",
                  let items = reply.children, items.count <= 192, items.allSatisfy({ (0..<192).contains($0.index) }),
                  Set(items.map(\.index)).count == items.count else { return nil }
            return items
        }
        func child(_ name: String, in items: [FishingHUDNode]) -> Int? {
            let matches = items.filter { $0.name == name }
            return matches.count == 1 ? matches[0].index : nil
        }
        guard let roots = try await rows([]), roots.count == 1, let root = child("InLevelMainPage", in: roots),
              let page = try await rows([root]), let group = child("GrpMainPage", in: page),
              let main = try await rows([root, group]), let map = child("MapInfo", in: main),
              let info = try await rows([root, group, map]), child("BtnExitDungeon", in: info) != nil,
              let container = child("ActionPanelContainer", in: main) else { return .unknown }
        var path = [root, group, container]
        for name in ["ActionBtnPanel", "GrpSkill"] {
            guard let nodes = try await rows(path), let index = child(name, in: nodes) else { return .unknown }
            path.append(index)
        }
        guard let slots = try await rows(path), slots.count == 3,
              let one = child("Skill1Grp", in: slots), let three = child("Skill3Grp", in: slots),
              child("Skill4Grp", in: slots) != nil else { return .unknown }
        var primary = path + [one]
        for name in ["Slot1", "ActionBtn_Skill1(Clone)"] {
            guard let nodes = try await rows(primary), let index = child(name, in: nodes) else { return .unknown }
            primary.append(index)
        }
        guard let buttons = try await rows(primary), buttons.filter({ $0.name == "ImgHighlight" }).count == 1,
              buttons.contains(where: { $0.name == "ImgHighlight" && $0.button == true }),
              let third = try await rows(path + [three]), let slot = child("Slot3", in: third),
              let content = try await rows(path + [three, slot]) else { return .unknown }
        if content.isEmpty && third.count == 1 { return .waiting }
        guard child("Slot3Key", in: third) != nil, content.count == 1, content[0].name == "ActionBtn_Skill2(Clone)",
              content[0].components?.contains("MonoBattleBtn") == true else { return .unknown }
        return .ready
    }

    /// 一次有限的水平转向，复测活鱼方位后才允许沿原流程抛竿。
    private func alignFishing(bait: FaritoneBait, scene: Int, canTurn: Bool,
                              check: @escaping @MainActor @Sendable () throws -> Void,
                              report: @escaping @MainActor @Sendable (String) -> Void) async throws -> Bool {
        let started = ContinuousClock.now
        guard let frame = try await operation("gathering.get_state", params: ["v": 1, "include_pond": true], check: check),
              frame.v == 1, frame.ready == true, frame.in_world == true, frame.scene_id == scene,
              frame.pages == ["InLevelMainPage"], let facing = frame.camera?.heading_deg,
              let fish = frame.entities, let ts = frame.ts, let expiry = frame.expires_ms, expiry > ts,
              expiry - ts <= 200, ContinuousClock.now - started < .milliseconds(expiry - ts) else {
            throw MapRouteError("无法确认当前鱼群和镜头方向，未抛竿。")
        }
        guard let target = FaritonePondFish.target(fish, bait: bait, facing: facing) else {
            let names = Set(fish.compactMap { $0.bait?.title }).sorted().joined(separator: "、")
            guard canTurn, names.isEmpty else {
                throw MapRouteError("前方未找到适用「\(bait.title)」的鱼，未抛竿。附近可用鱼饵：\(names.isEmpty ? "未知" : names)")
            }
            await report("未读到已知鱼种，沿当前朝向抛竿。")
            return false
        }
        let error = abs(MapRouteCalibration.angleDifference(target.heading, facing))
        await report("附近 \(fish.count) 条鱼，匹配「\(bait.title)」，水平偏差 \(Int(error.rounded()))°。")
        if error <= 5 { return false }
        guard canTurn, capabilities["nav.turn"]?.supported == true else {
            throw MapRouteError("目标鱼已偏离抛竿方向，未抛竿。")
        }
        let params: [String: Any] = ["nav_version": 1, "scene": "Level", "max_age_ms": 200,
                                     "heading_deg": target.heading, "tolerance_deg": 2, "timeout_ms": 2500]
        guard let reply = try await operation("nav.turn", params: params, timeout: .seconds(4), check: check),
              reply.nav_version == 1, reply.confirmed == true, let heading = reply.heading_deg,
              (0..<360).contains(heading), abs(MapRouteCalibration.angleDifference(target.heading, heading)) <= 2 else {
            throw MapRouteError("钓鱼水平转向未确认，未抛竿。")
        }
        return true
    }

    /// 只接受插件提供的原生钓鱼状态和短期令牌。旧插件继续使用已有的入口交互。
    func runFishing(expectedPID: Int32, bait: FaritoneBait, settings: AutoFishingSettings,
                    check: @escaping @MainActor @Sendable () throws -> Void,
                    report: @escaping @MainActor @Sendable (String) -> Void) async throws -> String {
        defer { close() }
        guard settings[.whole] > 0 else { throw MapRouteError("钓鱼任务超时设置为 0 秒，未开始操作。") }
        let deadline = ContinuousClock.now + .seconds(settings[.whole])
        let validate: @MainActor @Sendable () throws -> Void = {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw MapRouteError("钓鱼任务已达到时间上限。") }
            try check()
        }
        let supported = try await connectControl(expectedPID: expectedPID, requiring: ["gathering.fishing", "gathering.fishing_press"])
        if !supported {
            await report("当前插件仅支持钓鱼入口，正在核对交互选项…")
            let entered = try await enterFishing(expectedPID: expectedPID, check: validate)
            return entered ? "旧版 Faritone 已进入钓鱼页。需更新插件才能继续原生操作。"
                : "旧版 Faritone 已提交交互，未确认进入钓鱼页。"
        }
        var progress = FaritoneFishingProgress(bait: bait, biteTimeout: .seconds(settings[.bite]))
        var scene: Int?
        var lastStatus: String?
        var missingSince: ContinuousClock.Instant?
        var unavailableSince: ContinuousClock.Instant?
        var lastObservation: String?
        var observedPanel = false
        var equipped = bait
        var aimed = false
        while true {
            try await validate()
            let started = ContinuousClock.now
            // 切换面板时可能暂时没有活动页。只重读状态，不重发刚才的交互。
            guard let response = try await operation("gathering.fishing", params: ["v": 1], check: validate) else {
                if let unavailableSince, started - unavailableSince >= .seconds(3) {
                    throw MapRouteError("Faritone 连续 3 秒无法读取钓鱼页面，已停止。")
                }
                unavailableSince = unavailableSince ?? started
                try await Task.sleep(for: .milliseconds(150))
                continue
            }
            unavailableSince = nil
            guard response.v == 1, let current = response.scene_id, current != 0, scene == nil || scene == current,
                  let pages = response.pages, let state = response.fishing, state.controls.count <= 32,
                  let ts = response.ts, let expiry = response.expires_ms, expiry > ts, expiry - ts <= 200 else {
                throw MapRouteError("Faritone 钓鱼数据不完整或场景已改变，已停止。")
            }
            scene = current
            // 只在控件状态变化时记录原生标识，不记录令牌或页面正文。
            let observation = state.summary(pages: pages)
            if observation != lastObservation {
                Logger(subsystem: "io.bettergi.mac.prototype", category: "Fishing").notice("\(observation, privacy: .public)")
                lastObservation = observation
            }
            let world = pages == ["InLevelMainPage"]
            let panel = pages.count == 1 && pages[0].localizedCaseInsensitiveContains("fish")
            guard state.phase == .unknown || (state.phase == .world ? world : panel) else {
                throw MapRouteError("钓鱼页面与阶段不一致，未执行操作。")
            }
            if panel { observedPanel = true }
            if state.phase == .prepare, bait == .current {
                equipped = state.selected_bait.flatMap(FaritoneBait.init(rawValue:)) ?? .current
            }
            let step: FaritoneFishingProgress.Step
            if observedPanel && world && progress.submitted.contains("start") {
                let phase = try await fishingHUD(check: validate)
                step = try progress.mainHUD(phase)
            } else {
                if observedPanel && world { throw MapRouteError("已返回大世界，停止钓鱼。") }
                step = try progress.next(state)
            }
            let message: String
            switch step {
            case .enter:
                guard capabilities["gathering.execute"] != nil,
                      try await submitOption(named: ["钓鱼", "Fishing"], expectedScene: current, check: validate) == current else {
                    throw MapRouteError("未确认唯一钓鱼选项，请站在钓鱼点。")
                }
                progress.accepted("enter")
                message = "已提交钓鱼交互，等待准备页。"
            case .cast:
                // 转向完成后回到循环重新读取动作栏，避免旧画面触发输入。
                if capabilities["gathering.pond"]?.available == true, equipped != .current {
                    let turned = try await alignFishing(bait: equipped, scene: current, canTurn: !aimed,
                                                        check: validate, report: report)
                    if turned {
                        aimed = true
                        continue
                    }
                }
                // 读取动作栏跨越多个游戏帧，输入前重新核验场景、角色和时限。
                let checked = ContinuousClock.now
                guard capabilities["combat.action"]?.available == true,
                      let actor = try await operation("combat.state", params: ["version": 1], check: validate),
                      actor.version == 1, actor.in_world == true, actor.observed != nil, actor.defeated != true,
                      actor.interrupted != true, let sequence = actor.seq, sequence > 0, let timestamp = actor.ts,
                      let fresh = try await operation("gathering.fishing", params: ["v": 1], check: validate),
                      fresh.v == 1, fresh.scene_id == current, fresh.pages == pages, fresh.fishing?.phase == .world,
                      ContinuousClock.now - checked < .milliseconds(200), ContinuousClock.now - started < .milliseconds(850) else {
                    throw MapRouteError("抛竿前无法确认游戏状态或读取超时，未操作。")
                }
                try await submitKey("MouseLeft", milliseconds: 85, sequence: sequence, timestamp: timestamp, check: validate)
                progress.accepted("cast")
                message = "已沿当前朝向短按抛竿，正在确认动作栏变化。"
            case .press(let action):
                guard let token = state.token(for: action, bait: bait),
                      ContinuousClock.now - started < .milliseconds(expiry - ts) else {
                    if let missingSince, ContinuousClock.now - missingSince >= .seconds(3) {
                        throw MapRouteError(action == "select_bait" ? "未读到可用的「\(bait.title)」材料 ID，请检查鱼饵或手动选择。"
                            : "未读到唯一且可用的钓鱼控件（\(action)），已停止。")
                    }
                    missingSince = missingSince ?? .now
                    try await Task.sleep(for: .milliseconds(150))
                    continue
                }
                missingSince = nil
                let reply = try await operation("gathering.fishing_press", params: ["v": 1, "token": token], check: validate)
                guard reply?.v == 1, reply?.submitted == true, reply?.action == action, reply?.scene_id == current else {
                    throw MapRouteError("未收到有效的钓鱼操作回执，不重复操作。")
                }
                if action == "lift" { return "已提交提竿，请手动控制鱼条。尚未确认渔获。" }
                progress.accepted(action)
                message = switch action {
                case "start": "已点击开始钓鱼，等待进入。"
                case "open_bait": "正在打开换饵面板…"
                case "select_bait": "正在核对选中的「\(bait.title)」…"
                default: "已确认鱼饵，等待换饵面板关闭。"
                }
            case .wait(let value):
                missingSince = nil
                message = value
            }
            if message != lastStatus {
                lastStatus = message
                await report(message)
            }
            try await Task.sleep(for: .milliseconds(state.phase == .waiting ? 100 : 200))
        }
    }

    /// 独立钓鱼仅提交经过快照核对的入口交互。插件不提供鱼饵和鱼条时由玩家接手。
    func enterFishing(expectedPID: Int32, check: @escaping @MainActor @Sendable () throws -> Void) async throws -> Bool {
        defer { close() }
        guard try await connectControl(expectedPID: expectedPID, requiring: ["gathering.get_state", "gathering.execute"]) else {
            throw Failure(message: "Faritone 缺少钓鱼交互接口，请检查插件版本。")
        }
        guard let scene = try await submitOption(named: ["钓鱼", "Fishing"], check: check) else {
            throw Failure(message: "Faritone 没有读到钓鱼选项，请站在出现钓鱼提示的位置。")
        }
        // queued 只说明交互已入队。后续只读页面，不重发交互，也不根据等待时间推断成功。
        let deadline = ContinuousClock.now + .seconds(5)
        while .now < deadline {
            try await Task.sleep(for: .milliseconds(200))
            let state = try await operation("gathering.get_state", params: ["v": 1, "include_options": false], check: check)
            guard state?.v == 1, state?.ready == true, state?.scene_id == scene, let pages = state?.pages else {
                return false
            }
            if pages.contains(where: { $0.localizedCaseInsensitiveContains("fish") }) { return true }
            if pages != ["InLevelMainPage"] { return false }
        }
        return false
    }

    /// 其他采集入口沿用是否提交成功的返回值。
    func interactWithOption(named names: Set<String>, check: @escaping @MainActor @Sendable () throws -> Void) async throws -> Bool {
        try await submitOption(named: names, check: check) != nil
    }

    /// 返回已提交选项所属场景，供调用方核验后续页面。
    private func submitOption(named names: Set<String>, expectedScene: Int? = nil, check: @escaping @MainActor @Sendable () throws -> Void) async throws -> Int? {
        var selectedName: String?
        var scene: Int? = expectedScene
        // 切回游戏后先等待可操作快照。只有尚未提交选择时才允许重新读取。
        let deadline = ContinuousClock.now + .seconds(2)
        while true {
            let started = ContinuousClock.now
            guard let state = try await operation("gathering.get_state", params: ["v": 1, "include_options": true], check: check),
                  state.v == 1, state.ready == true, state.in_world == true, state.pages == ["InLevelMainPage"],
                  let currentScene = state.scene_id, scene == nil || scene == currentScene else {
                throw Failure(message: "Faritone 尚未确认原神主界面或场景已变化。")
            }
            scene = currentScene
            if selectedName == nil, state.snapshot == nil || state.options?.isEmpty != false, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(120))
                continue
            }
            guard let snapshot = state.snapshot, UUID(uuidString: snapshot) != nil,
                  let timestamp = state.ts, let expiry = state.expires_ms, expiry > timestamp,
                  expiry - timestamp <= 200, ContinuousClock.now - started < .milliseconds(expiry - timestamp) else {
                throw Failure(message: "Faritone 采集场景或交互快照无效。")
            }
            let options = state.options ?? []
            if options.isEmpty && selectedName == nil { return nil }
            let matches = options.filter { names.contains($0.name) }
            guard matches.count == 1, let option = matches.first, UUID(uuidString: option.token) != nil,
                  selectedName == nil || (option.name == selectedName && option.selected) else {
                throw Failure(message: "Faritone 未确认唯一的目标交互项。")
            }
            let reply = try await operation("gathering.execute", params: ["v": 1, "op": "interact",
                "snapshot": snapshot, "token": option.token], check: check)
            guard reply?.v == 1 else { throw Failure(message: "Faritone 采集回执版本不符。") }
            if reply?.status == "queued" { return currentScene }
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
        let build = try Self.gameBuild(pid: expectedPID)
        try await openSocket(until: deadline)
        var hello: [String: Any] = ["protocol_version": 1, "game_build": build]
        if let token { hello["token"] = token }
        let reply = try await request(id: "hello", method: "hello", params: hello, until: deadline)
        guard reply.protocol_version == 1, reply.game_build == build else {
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
                    // 格子不在列表、页面变化和控件不可用都会拒绝选择，不能据此断言玩家未拥有。
                    if method == "instrument.bag", error.code == "E_NOT_READY",
                       params["action"] as? String == "select", let name = params["name"] as? String {
                        throw MapRouteError("无法在小道具页选中「\(name)」。请让目标乐器出现在列表中，或在演奏设置中改选已有乐器。")
                    }
                    if method == "gathering.fishing", error.code == "E_NOT_READY" { return nil }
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
        // 中继冷启动或游戏重启时套接字可能暂未监听。仅在发送 hello 前重试。
        while true {
            try Task.checkCancellation()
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
                let code = errno
                if (code == ENOENT || code == ECONNREFUSED), .now + .milliseconds(100) < deadline {
                    closeSocket()
                    try await Task.sleep(for: .milliseconds(100))
                    continue
                }
                guard code == EINPROGRESS else {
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
            break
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
