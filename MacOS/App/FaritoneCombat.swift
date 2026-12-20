import Foundation

/// 一个战斗任务独占一条控制连接。策略、角色表和按键时序只在宿主中处理。
@MainActor
final class FaritoneCombat {
    typealias Pick = (FaritoneRouteTelemetry) async throws -> Bool
    struct Finished: Error {}
    let client = FaritoneRouteTelemetry()
    private let game: MapGameSession
    private let pick: Pick?
    private var scene: Int?
    private var identities = [String]()
    /// 只有不同代次的明确脱战观测才能跨过确认窗口，未知会打断计时。
    struct FinishDetector {
        private var engaged = false
        private var clearSince: ContinuousClock.Instant?
        private var lastSequence: UInt64 = 0

        mutating func observe(_ state: FaritoneRouteTelemetry.CombatState, at now: ContinuousClock.Instant,
                              enabled: Bool, delay: Duration) throws -> Bool {
            guard state.sequence >= lastSequence else { throw MapRouteError("战斗状态序号回退。") }
            defer { lastSequence = state.sequence }
            if state.engaged == true { engaged = true }
            guard enabled, engaged, state.engaged == false else {
                clearSince = nil
                return false
            }
            if let clearSince { return state.sequence > lastSequence && now - clearSince >= delay }
            clearSince = now
            return false
        }
    }
    private var detector = FinishDetector()
    private var nextTurn = ContinuousClock.now
    private var nextPick = ContinuousClock.now
    private var start = ContinuousClock.now
    private var options: AutoFightTask.Options?
    private(set) var names = [String]()

    init(game: MapGameSession, pick: Pick?) {
        self.game = game
        self.pick = pick
    }

    func open(team: String, options: AutoFightTask.Options?, readOnly: Bool = false) async throws {
        try game.prepareTelemetryRouteInput()
        let methods: Set<String> = readOnly ? ["avatar.state"] : ["avatar.state", "combat.state", "combat.action"]
        guard try await client.connectControl(expectedPID: game.processIdentifier, requiring: methods) else {
            throw MapRouteError("请更新支持角色与单次战斗输入的 Faritone。")
        }
        let state = try await sample()
        scene = state.scene_id
        identities = state.members.map(\.identity)
        let manual = team.split(whereSeparator: { $0 == "," || $0 == "，" }).map(AutoFightFinishOptions.clean)
        guard manual.isEmpty || manual.count == identities.count else { throw MapRouteError("手动队伍人数与原生槽位不符。") }
        names = try state.members.enumerated().map { index, member in
            let actual = CombatStrategyLibrary.avatar(recognizedName: member.name) ?? CombatStrategyLibrary.avatar(named: member.identity)
            if manual.isEmpty { return actual?.name ?? member.name }
            guard let expected = CombatStrategyLibrary.avatar(named: manual[index]),
                  actual == nil || actual?.name == expected.name else { throw MapRouteError("手动队伍与第 \(index+1) 槽不符。") }
            return expected.name
        }
        guard Set(names).count == names.count else { throw MapRouteError("队伍名称有重复，无法确定槽位。") }
        if let slot = options?.guardianSlot, !identities.indices.contains(slot - 1) {
            throw MapRouteError("盾奶位超出了原生队伍范围。")
        }
        self.options = options
        start = .now
    }

    /// 每次切人和输入前核对场景、槽位、角色和前台。
    func sample(slot: Int? = nil) async throws -> FaritoneAvatar {
        try game.checkCombatInput()
        guard let state = try await client.avatarState(), let active = state.active, active.health.alive != false,
              scene == nil || (scene == state.scene_id && identities == state.members.map(\.identity)) else {
            throw MapRouteError("Faritone 队伍、场景或出战状态失效，已停止战斗。")
        }
        try game.checkCombatInput()
        if let slot, slot != active.slot {
            try await client.switchAvatar(slot, in: state)
            let fresh = try await sample()
            guard fresh.active_slot == slot else { throw MapRouteError("未确认切换到第 \(slot) 槽。") }
            return fresh
        }
        return state
    }

    /// 未知交战状态不触发结束。先观察到交战，再等待连续更新的脱战证据。
    func refresh() async throws {
        try game.checkCombatInput()
        let state = try await client.combatState()
        let now = ContinuousClock.now
        let enabled = options.map { $0.detectFinish && now - start >= $0.finish.blockAtStart } ?? false
        if try detector.observe(state, at: now, enabled: enabled, delay: options?.finish.probe ?? .zero) {
            _ = try await sample()
            throw Finished()
        }
        let turn = options?.targetEnemies == true && .now >= nextTurn ? state.targetYawError : nil
        if options?.detectSwimming == true || turn != nil {
            let motion = try await client.combatMotion(turn: turn) { [game] in try game.checkCombatInput() }
            if motion == .swimming { throw MapRouteError("Faritone 检测到游泳，停止战斗。") }
            if turn != nil { nextTurn = .now + (options?.targetInterval ?? .milliseconds(100)) }
        }
        if options?.pickDuringCombat == true, .now >= nextPick, let pick {
            _ = try await pick(client)
            nextPick = .now + .milliseconds(300)
        }
    }

    func prepareRecording() {
        options?.targetEnemies = false
        options?.pickDuringCombat = false
    }

    func collect(turns: Int) async throws {
        guard let loot = options?.loot, loot.scan, let pick, loot.threshold < 2 || turns >= loot.threshold,
              loot.eliteOnly == .closed else { return }
        options = nil
        let limit = ContinuousClock.now + loot.scanLength
        while .now < limit {
            _ = try await sample()
            guard try await client.combatState().engaged == false, try await pick(client) else { break }
            try await Task.sleep(for: .milliseconds(160))
        }
    }

    /// 只发送有时限的完整按键。禁止把组合键拆成顺序动作。
    func press(_ key: String, _ duration: Duration, slot: Int) async throws {
        let fresh = try await sample()
        guard fresh.active_slot == slot else { throw MapRouteError("出战角色已变化。") }
        try await client.combatInput(key, milliseconds: max(1, Int(duration / .milliseconds(1)))) { [game] in
            try game.checkCombatInput()
        }
    }

    nonisolated static func key(_ input: CombatInput) throws -> String {
        if input == .mouse(0) { return "MouseLeft" }
        if input == .mouse(1) { return "MouseRight" }
        if input == .mouse(2) { return "MouseMiddle" }
        if input == CombatInput(named: "shift") { return "ShiftLeft" }
        for key in ["W","A","S","D","E","Q","Z","Space"] where CombatInput(named: key) == input { return key }
        throw MapRouteError("Faritone 不支持该战斗键位。")
    }

    /// 单键按住使用一次战斗输入。重叠时将同一角色的一段短按放在同一个输入租约中。
    func chord(_ key: String, pulses: [MapCombatCommands.Pulse], slot: Int) async throws {
        guard try await sample().active_slot == slot else { throw MapRouteError("组合输入前出战角色已变化。") }
        try await client.combatChord(key, pulses: pulses) { [game] in try game.checkCombatInput() }
    }

    /// 预检本轮后才允许输入。保留按住期间的普攻节奏和中键回正。
    nonisolated static func compile(_ commands: [MapCombatCommands.Command]) throws -> [MapCombatCommands.Command] {
        var result = [MapCombatCommands.Command]()
        var time = Duration.zero
        var pending: (CombatInput, Duration, MapCombatCommands.Target)?
        var pulses = [MapCombatCommands.Pulse]()
        let unsupported = MapRouteError("Faritone 无法执行该组合、鼠标位移、滚轮或超过 3 秒的按住动作。")
        for command in commands {
            var action = command.action
            if let (key, began, target) = pending {
                guard target == command.target else { throw unsupported }
                switch action {
                case .wait(let d):
                    if d > .zero { pulses.append(.wait(d)) }
                    time += d
                    continue
                case .atTime(let t):
                    guard t >= time else { throw unsupported }
                    if t > time { pulses.append(.wait(t - time)) }
                    time = t
                    continue
                case .press(let input):
                    let button = try self.key(input)
                    guard input != key, button != "Q" else { throw unsupported }
                    pulses.append(.press(button, .milliseconds(65)))
                    time += .milliseconds(65)
                    continue
                case .attack(let length):
                    guard length <= .seconds(3), key != .mouse(0) else { throw unsupported }
                    let end = time + length
                    repeat {
                        pulses.append(.press("MouseLeft", .milliseconds(65)))
                        pulses.append(.wait(.milliseconds(135)))
                        time += .milliseconds(200)
                    } while time < end
                    continue
                case .up(let input) where input == key:
                    let hold = time - began
                    guard hold >= .zero && hold <= .seconds(3) else { throw unsupported }
                    let button = try self.key(key)
                    if pulses.contains(where: { if case .press = $0 { true } else { false } }) {
                        guard ["W","A","S","D","E","Space","ShiftLeft"].contains(button),
                              pulses.count <= 22, hold <= .seconds(2) else { throw unsupported }
                        action = .nativeChord(button, pulses)
                    } else { action = .nativeHold(button, hold) }
                    pulses.removeAll()
                    pending = nil
                default: throw unsupported
                }
            }
            switch action {
            case .down(let key): pending = (key, time, command.target); continue
            case .up, .cursor, .recordedMovement, .moveBy, .scroll: throw unsupported
            case .atTime(let t): time = t
            case .press(let key): action = .nativeHold(try self.key(key), .milliseconds(65))
            case .movement(let keys, let d):
                guard keys.count == 1, d <= .seconds(3) else { throw unsupported }
                action = .nativeHold(keys.uppercased(), d)
            case .skill(let d, _, _), .charge(let d), .burst(let d), .jump(let d), .dash(let d):
                if d > .seconds(3) { throw unsupported }
            default: break
            }
            result.append(.init(target: command.target, action: action, rounds: command.rounds))
        }
        guard pending == nil else { throw unsupported }
        return result
    }
}
