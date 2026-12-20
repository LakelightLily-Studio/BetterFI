import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// 独立任务与路线动作共用同一套战斗输入和结束判定。
@MainActor
final class AutoFightTask {
    struct Options: Sendable {
        var timeout: Duration = .seconds(120)
        var detectFinish = true
        var targetEnemies = true
        var teamOverride = ""
        var finish = AutoFightFinishOptions()
        var targetInterval: Duration = .milliseconds(50)
        var targetLostDelay: Duration = .milliseconds(500)
        var cooldownRules = ""
        var guardianSlot: Int?
        var guardianHold = false
        var guardianSkip = false
        var guardianBurst = false
        var detectSwimming = true
        var pickDuringCombat = false
        var loot = CombatLootTask.Options()
        var damageMode = DamageMode.color
        var drawRecognition = true
    }

    private struct Frame: Decodable, Sendable {
        let playable: Bool
        let target: MapScreenPoint?
        let partyLoading: Bool
        let partyOpen: Bool
        let eliteExperience: Bool
        let swimming: Bool
        let targetBounds: CombatDetectionOverlay.Region?
        let reviveCandidate: Bool
    }

    enum DamageMode: String, Sendable {
        case disabled = "Disabled"
        case ocr = "Ocr"
        case color = "Color"
    }

    private struct TeamHUD: Decodable, Sendable {
        let coOp: Bool
        let activeSlot: Int?
        var team: [String?]?
        let slotCount: Int
        let nameRegions: [CombatDetectionOverlay.Region]?
    }

    private struct Skills: Decodable, Sendable {
        let activeSlot: Int?
        let burstReady: [Int]
        let lowHealth: Bool
    }

    private enum BattleExit: Sendable { case confirmed, timeLimit, searchLimit }
    private enum SearchResult { case foundEnemy, missed, unavailable }
    private struct SearchLimit: Error {}

    private let native: FaritoneCombat?
    private let game: MapGameSession
    private let worker: MapRecognitionWorker
    private let status: (String) -> Void
    private let pick: ((CGImage) async throws -> Bool)?
    private let overlay = CombatDetectionOverlay()
    private let skillOverlay = CombatDetectionOverlay()
    private lazy var damageReader = CombatDamageReader()
    private lazy var textReader = MapTextReader()
    private var selectedSlot: Int?
    private var team: [CombatStrategyLibrary.Avatar?] = []
    private var skillReadyAt: [Int: ContinuousClock.Instant] = [:]
    private var lastCheck = ContinuousClock.now
    private var battleStarted = ContinuousClock.now
    private var lastSeek = ContinuousClock.now
    private var lostTargetAt: ContinuousClock.Instant?
    private var visibleSkips = 0
    private var searchMisses = 0
    private var limitSearchMisses = false
    private var cooldownRules: [String: Double] = [:]
    private var manualTeam = false
    private var sawEliteExperience = false
    private var battleTurns = 0
    private var lastCombatImage: CGImage?
    private var nextBattlePickup = ContinuousClock.now
    private var comboFinished = false
    private var usesComboSkills = false
    private var comboSkillCooldowns: [Int: CombatComboSkillCooldown] = [:]
    private var comboBurstReady: Set<Int> = []
    private var triedIdentifyActiveAvatar = false

    init(game: MapGameSession, worker: MapRecognitionWorker, status: @escaping (String) -> Void,
         nativePick: FaritoneCombat.Pick? = nil, pick: ((CGImage) async throws -> Bool)? = nil) {
        native = game.nativeAvatars ? FaritoneCombat(game: game, pick: nativePick) : nil
        self.game = game
        self.worker = worker
        self.status = status
        self.pick = pick
    }

    func run(_ commands: [MapCombatCommands.Command], options: Options = .init(), requireConfirmedFinish: Bool = false) async throws {
        try await run([.init(title: "", commands: CombatStrategyLibrary.normalized(commands))],
                      autoMatch: false, options: options, requireConfirmedFinish: requireConfirmedFinish)
    }

    func run(_ strategies: [CombatStrategyLibrary.Strategy], autoMatch: Bool, options: Options,
             requireConfirmedFinish: Bool = false) async throws {
        try await withSession(team: options.teamOverride, options: options) {
            try await runBattle(strategies, autoMatch: autoMatch, options: options, requireConfirmedFinish: requireConfirmedFinish)
        }
    }

    /// 每次运行重新协商原生能力。取消或异常时断开连接以归还输入。
    private func withSession<T>(team: String, options: Options?, readOnly: Bool = false,
                                body: @MainActor () async throws -> T) async throws -> T {
        guard let native else { return try await body() }
        do {
            try await native.open(team: team, options: options, readOnly: readOnly)
            self.team = native.names.map(Self.knownAvatar)
            selectedSlot = try await native.sample().active_slot
            let value = try await body()
            await native.client.close()
            return value
        } catch {
            await native.client.close()
            throw error
        }
    }

    private func runBattle(_ strategies: [CombatStrategyLibrary.Strategy], autoMatch: Bool, options: Options,
                           requireConfirmedFinish: Bool) async throws {
        defer { overlay.hide() }
        let strategy = try await prepareFight(strategies, autoMatch: autoMatch, options: options)
        if native != nil, options.guardianSlot != nil && options.guardianBurst {
            throw MapRouteError("Faritone 暂无爆发就绪读数，请关闭盾奶位爆发。")
        }
        battleStarted = .now
        lastCheck = battleStarted
        sawEliteExperience = false
        limitSearchMisses = strategy.conditional == nil && strategy.combo == nil && !strategy.recording
        let exit = try await withThrowingTaskGroup(of: BattleExit.self) { group in
            group.addTask {
                do {
                    try await self.fight(strategy, options: options)
                    return .confirmed
                } catch is FaritoneCombat.Finished {
                    return .confirmed
                } catch is SearchLimit {
                    return .searchLimit
                }
            }
            group.addTask {
                try await Task.sleep(for: options.timeout)
                return .timeLimit
            }
            defer { group.cancelAll() }
            return try await group.next() ?? .confirmed
        }
        try Task.checkCancellation()
        if requireConfirmedFinish && options.detectFinish && exit != .confirmed {
            let reason = exit == .timeLimit ? "已到达自动战斗时限" : "旋转寻敌次数达到上限"
            throw MapRouteError("\(reason)，清场未确认。")
        }
        if let native {
            if exit == .confirmed {
                try await native.collect(turns: battleTurns)
                status("Faritone 已确认脱战。")
            } else if requireConfirmedFinish {
                throw MapRouteError("Faritone 未确认清场，停止路线。")
            }
        } else { try await collectAfterBattle(options, allowPartySwitch: exit == .confirmed) }
        switch exit {
        case .confirmed: break
        case .timeLimit: status("已到达自动战斗时限，出招已停止，清场未确认。")
        case .searchLimit: status("旋转寻敌次数达到上限，出招已停止，清场未确认。")
        }
    }

    /// 单次路线策略只执行一次。它也需要确认游戏 HUD，避免在菜单里发送攻击。
    func runOnce(_ commands: [MapCombatCommands.Command], teamOverride: String = "") async throws {
        defer { overlay.hide() }
        let commands = try CombatStrategyLibrary.normalized(commands)
        if native != nil {
            return try await withSession(team: teamOverride, options: nil) {
                _ = try await execute(commands, round: 1, options: nil)
            }
        }
        try await waitForPlayableFrame()
        if !teamOverride.isEmpty || commands.contains(where: { if case .avatar = $0.target { true } else { false } }) {
            try await loadParty(override: teamOverride)
        }
        _ = try await execute(commands, round: 1, options: nil)
    }

    private func prepareFight(_ strategies: [CombatStrategyLibrary.Strategy], autoMatch: Bool,
                              options: Options) async throws -> CombatStrategyLibrary.Strategy {
        if native == nil {
            status("自动战斗 · 等待游戏画面")
            try await waitForPlayableFrame()
        }
        guard let first = strategies.first else { throw MapRouteError("没有可运行的战斗策略。") }
        if native == nil, autoMatch || !first.names.isEmpty || first.conditional != nil || first.combo != nil || !options.teamOverride.isEmpty
            || options.guardianSlot != nil || !options.cooldownRules.isEmpty {
            status("自动战斗 · 识别队伍")
            try await loadParty(override: options.teamOverride)
        }
        let partyNames = Set(team.compactMap { $0?.name })
        for item in AutoFightFinishOptions.fields(options.cooldownRules) {
            let parts = item.split(whereSeparator: { $0 == "," || $0 == "，" }).map(AutoFightFinishOptions.clean)
            guard let name = parts.first else { continue }
            cooldownRules[AutoFightFinishOptions.name(name)] = parts.count == 2
                ? AutoFightFinishOptions.number(parts[1], in: 0...120) ?? 0 : 0
        }
        return autoMatch ? try CombatStrategyLibrary.select(strategies, for: partyNames) : first
    }

    private func fight(_ strategy: CombatStrategyLibrary.Strategy, options: Options) async throws {
        let partyNames = Set(team.compactMap { $0?.name })
        if let combo = strategy.combo {
            try await executeCombo(combo, options: options)
            return
        }
        if native == nil && options.finish.turnToFindEnemy && options.finish.initialSearch && !strategy.recording {
            _ = try await searchForEnemy(options, startingWith: inspect())
        }
        if let conditional = strategy.conditional {
            try await executeConditional(conditional, party: partyNames, options: options)
            return
        }
        guard strategy.commands.contains(where: {
            if case .avatar(let name) = $0.target { partyNames.contains(name) } else { true }
        }) else { throw MapRouteError("当前队伍没有可执行此策略的角色。") }
        var options = options
        // 键鼠录制控制镜头和动作时序，只在整轮结束后做脱战检查。
        if strategy.recording {
            native?.prepareRecording()
            options.targetEnemies = false
            options.finish.turnToFindEnemy = false
            options.guardianSlot = nil
        }
        var commandOptions = options
        if strategy.recording { commandOptions.pickDuringCombat = false }
        var round = 0
        while true {
            guard try await prepareTurn(options) else {
                try await Task.sleep(for: .milliseconds(200))
                continue
            }
            round += 1
            let title = strategy.title.isEmpty ? "自动战斗" : strategy.title
            status("\(title) · 第 \(round) 轮")
            var finished = try await execute(strategy.commands, round: round, options: commandOptions)
            if !finished && options.detectFinish { finished = try await findEndOfFight(options) }
            if finished {
                status("已检测到战斗结束。")
                return
            }
        }
    }

    /// 两套控制方案共用策略循环，仅原版消费画面。
    private func prepareTurn(_ options: Options) async throws -> Bool {
        if let native {
            try await native.refresh()
            return true
        }
        let frame = try await inspect()
        try await checkSwimming(frame, enabled: options.detectSwimming)
        guard frame.playable else { return false }
        try await serviceCombatFrame(frame, options: options)
        return true
    }

    private func loadParty(override: String) async throws {
        team = []
        selectedSlot = nil
        manualTeam = false
        if !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            manualTeam = true
            let names = override
                .split(whereSeparator: { $0 == "," || $0 == "，" })
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard (1...4).contains(names.count) else { throw MapRouteError("请按槽位填写 1～4 名队伍角色。") }
            team = try names.map { name in
                guard let avatar = CombatStrategyLibrary.avatar(named: name) else {
                    throw MapRouteError("未知队伍角色「\(name)」。")
                }
                return avatar
            }
            let hud = try await partyHUD()
            if let hud, hud.coOp && hud.slotCount > 0 && hud.slotCount != team.count {
                throw MapRouteError("联机时当前只可操控 \(hud.slotCount) 名角色，请按实际槽位填写队伍。")
            }
            selectedSlot = hud?.activeSlot.map { $0 + 1 }
            return
        }
        var bestWasCoOp: Bool?
        for attempt in 0..<5 {
            if let hud = try await partyHUD(identify: true), let names = hud.team,
               (1...4).contains(hud.slotCount), names.count == hud.slotCount {
                let identified = names.map(Self.knownAvatar)
                let counts = Dictionary(grouping: identified.compactMap { $0?.name }, by: { $0 })
                let candidate = identified.map { avatar in
                    avatar.flatMap { counts[$0.name]?.count == 1 ? $0 : nil }
                }
                let changed = bestWasCoOp != hud.coOp || team.count != candidate.count ||
                    zip(team, candidate).contains { previous, observed in
                        previous != nil && observed != nil && previous?.name != observed?.name
                    }
                // 候选身份保持在同一帧，避免不同的编队被合并。槽位选择以最后的布局为准。
                if changed || candidate.compactMap({ $0 }).count >= team.compactMap({ $0 }).count {
                    team = candidate
                    bestWasCoOp = hud.coOp
                }
                selectedSlot = hud.activeSlot.map { $0 + 1 }
                if team.allSatisfy({ $0 != nil }) { return }
            }
            if attempt < 4 { try await Task.sleep(for: .milliseconds(180)) }
        }
        guard !team.isEmpty else { throw MapRouteError("无法识别队伍槽位，请在自动战斗设置中按槽位指定队伍角色。") }
        let unknown = team.indices.filter { team[$0] == nil }.map { String($0 + 1) }.joined(separator: "、")
        if !unknown.isEmpty { status("自动战斗 · 第 \(unknown) 槽角色未识别，保留已识别角色") }
    }

    private func partyHUD(identify: Bool = false) async throws -> TeamHUD? {
        guard native == nil else { throw MapRouteError("原生战斗不能读取队伍截图。") }
        let image = try await game.capture()
        let result = try await worker.recognize(TeamHUD?.self,
                                                command: identify ? .combatTeam : .combatParty, image: image)
        guard identify, var hud = result, var names = hud.team, let regions = hud.nameRegions,
              names.count == regions.count else { return result }
        for slot in names.indices where Self.knownAvatar(names[slot]) == nil {
            let region = regions[slot]
            let crop = CGRect(x: region.x, y: region.y, width: region.width, height: region.height)
            do {
                let candidates = try await textReader.avatarNames(in: image, region: crop)
                names[slot] = candidates.lazy.compactMap(CombatStrategyLibrary.avatar(recognizedName:)).first?.name
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                names[slot] = nil
            }
        }
        hud.team = names
        return hud
    }

    private nonisolated static func knownAvatar(_ name: String?) -> CombatStrategyLibrary.Avatar? {
        guard let name, let avatar = CombatStrategyLibrary.avatar(named: name), avatar.nameEn != "Unknown" else { return nil }
        return avatar
    }

    /// 建树只读取队伍，不从此入口发送任何战斗输入。
    func recognizedParty(override: String) async throws -> [String] {
        if let native {
            return try await withSession(team: override, options: nil, readOnly: true) {
                guard team.allSatisfy({ $0 != nil }) else { throw MapRouteError("原生角色名不完整，请手动指定队伍。") }
                return native.names
            }
        }
        try await waitForPlayableFrame()
        try await loadParty(override: override)
        guard team.allSatisfy({ $0 != nil && $0?.nameEn != "Unknown" }) else {
            throw MapRouteError("自动连招需要确认全部出战角色，请在自动战斗设置中按槽位填写队伍。")
        }
        return team.compactMap { $0?.name }
    }

    /// 路线采集只要求能确认执行动作的角色，保留识别失败的槽位。
    func routeParty(override: String) async throws -> (team: [CombatStrategyLibrary.Avatar?], activeSlot: Int?) {
        try await waitForPlayableFrame()
        try await loadParty(override: override)
        return (team, selectedSlot)
    }

    func routeIsCoOp() async throws -> Bool { try await partyHUD()?.coOp == true }

    func runRouteCommands(_ commands: [MapCombatCommands.Command]) async throws {
        selectedSlot = nil
        try await runOnce(commands)
    }

    func selectRouteCharacter(_ slot: Int) async throws {
        selectedSlot = nil
        try await waitForPlayableFrame()
        try await switchSlot(slot)
    }

    private func executeCombo(_ plan: AutoComboPlan, options: Options) async throws {
        guard team.count == plan.party.count, team.compactMap({ $0?.name }) == plan.party else {
            throw MapRouteError("当前出战队伍与建树队伍不一致，请重新构建连招行为树。")
        }
        cooldownRules.merge(plan.manualCooldowns) { _, built in built }
        usesComboSkills = true
        defer {
            usesComboSkills = false
            skillOverlay.hide()
        }
        if native == nil && options.finish.turnToFindEnemy && options.finish.initialSearch {
            _ = try await searchForEnemy(options, startingWith: inspect())
        }
        var round = 0
        while true {
            guard try await prepareTurn(options) else {
                try await Task.sleep(for: .milliseconds(160))
                continue
            }
            round += 1
            status("自动连招 · 第 \(round) 轮")
            let executed = try await tick(plan.main, round: round, options: options)
            if !executed && !comboFinished {
                _ = try await tick(plan.fallback, round: round, options: options)
            }
            if comboFinished { break }
            if options.detectFinish && .now - lastCheck >= .seconds(3),
               try await findEndOfFight(options) { break }
            try await pause(.milliseconds(80))
        }
        status("已检测到战斗结束。")
    }

    private func tick(_ node: AutoComboPlan.Node, round: Int, options: Options, leadAvatar: String? = nil) async throws -> Bool {
        try Task.checkCancellation()
        if comboFinished { return true }
        switch node {
        case .group(let kind, let children):
            var all = true
            for child in children {
                let result = try await tick(child, round: round, options: options, leadAvatar: leadAvatar)
                if (kind == .selector || kind == .parallelOne) && result { return true }
                if kind == .sequence && !result { return false }
                all = all && result
            }
            return (kind == .sequence || kind == .parallelAll) && all
        case .ready(let skill, let name):
            return try await comboSkillReady(skill, name: name, allowVariant: leadAvatar == name, options: options)
        case .inputs(let commands):
            comboFinished = try await execute(commands, round: round, options: options)
            return true
        case .cast(let skill, let name, let hold, let requireReady, let children, let repetition):
            if requireReady || (native == nil && skill == .burst) {
                let ready = try await comboSkillReady(skill, name: name, allowVariant: leadAvatar == name, options: options)
                if !ready { return !requireReady }
            }
            let action: MapCombatCommands.Action = skill == .elemental
                ? .skill(hold: .milliseconds(hold ? 800 : 90), cooldown: .none, longPress: hold) : .burst(.milliseconds(90))
            comboFinished = try await execute([.init(target: .avatar(name), action: action, rounds: [])],
                                               round: round, options: options)
            if comboFinished { return true }
            switch repetition {
            case .count(let count):
                for _ in 0..<count {
                    for child in children { _ = try await tick(child, round: round, options: options, leadAvatar: name) }
                }
            case .duration(let duration):
                let deadline = ContinuousClock.now + duration
                repeat {
                    for child in children { _ = try await tick(child, round: round, options: options, leadAvatar: name) }
                    if comboFinished { return true }
                    try await pause(.milliseconds(30))
                } while .now < deadline
            case nil: break
            }
            return true
        }
    }

    private func comboSkillReady(_ skill: AutoComboPlan.Skill, name: String, allowVariant: Bool,
                                 options: Options) async throws -> Bool {
        guard let index = team.firstIndex(where: { $0?.name == name }), let avatar = team[index] else { return false }
        let slot = index + 1
        if let native {
            if skill == .burst { throw MapRouteError("Faritone 暂无爆发就绪读数，无法判断该连招节点。") }
            guard let cd = try await native.sample().members[index].game_skill_seconds else { throw MapRouteError("缺少战技冷却。") }
            return cd == 0
        }
        if skill == .burst {
            return try await burstReady(in: slot)
        }
        let manual = cooldownRules[name]
        let recorded = (comboSkillCooldowns[slot] ?? .init()).state(at: .now, manual: manual)
        if let manual, manual > 0 { return recorded == .ready }
        if selectedSlot != slot {
            guard recorded == .unknown else { return recorded == .ready }
            try await switchSlot(slot)
        }
        let image = try await game.capture()
        if let icon = try await inspectComboSkill(image, slot: slot, avatar: avatar, draw: options.drawRecognition,
                                                 allowVariant: allowVariant) {
            let ready = icon.isReady(allowVariant: allowVariant)
            if ready && icon.code == "01" {
                comboSkillCooldowns[slot, default: .init()].confirmOriginalReady(at: .now)
                skillReadyAt[slot] = .now
            } else if icon.code == "01", icon.cooldown, let measured = try await readCooldownNumber(image) {
                comboSkillCooldowns[slot, default: .init()].confirmCooldown(measured, observedAt: .now)
                noteSkill(slot: slot, measured: measured)
            }
            return ready
        }
        return (comboSkillCooldowns[slot] ?? .init()).state(at: .now, manual: nil) == .ready
    }

    private func burstReady(in slot: Int) async throws -> Bool {
        let skills = try await worker.recognize(Skills.self, command: .combatSkills, image: game.capture())
        guard let active = skills.activeSlot.map({ $0 + 1 }) else { return false }
        let ready = skills.burstReady.contains(slot)
        guard usesComboSkills else { return ready }
        if ready { comboBurstReady.insert(slot) }
        if active == slot && !ready { comboBurstReady.remove(slot) }
        return ready || (active != slot && comboBurstReady.contains(slot))
    }

    /// 切人后重新读场上爆发。按键提交后根据图标和队伍栏确认是否进入爆发动作。
    private func useRecognizedBurst(hold: Duration) async throws {
        let before = try await worker.recognize(Skills.self, command: .combatSkills, image: game.capture())
        guard let slot = before.activeSlot.map({ $0 + 1 }), before.burstReady.contains(slot) else { return }
        try await retryBurstWhileReady(
            pauseAfterCast: .milliseconds(1500),
            press: {
                let release = try self.game.beginCombatInput(.key(kVK_ANSI_Q))
                defer { self.game.release(release) }
                self.comboBurstReady.remove(slot)
                try await self.pause(hold)
            }, observe: {
                let frame = try await self.inspect()
                guard frame.playable else { return false }
                let skills = try await self.worker.recognize(Skills.self, command: .combatSkills, image: self.game.capture())
                return skills.activeSlot == slot - 1 && skills.burstReady.contains(slot)
            }, wait: { try await self.pause($0) }
        )
    }

    private func inspectComboSkill(_ image: CGImage, slot: Int, avatar: CombatStrategyLibrary.Avatar, draw: Bool,
                                   allowVariant: Bool = false) async throws -> CombatComboSkillIcon? {
        let icon = try await worker.recognize(CombatComboSkillIcon?.self, command: .combatElementalSkill, image: image)
        guard let icon, icon.belongs(to: avatar.nameEn, in: slot) else {
            skillOverlay.hide()
            return nil
        }
        if draw {
            let ready = icon.isReady(allowVariant: allowVariant)
            skillOverlay.show(icon.bounds, within: try game.combatDrawingBounds(),
                              caption: "\(avatar.name) · E \(icon.code) · \(ready ? "就绪" : "冷却中")",
                              color: ready ? .systemGreen : .systemOrange)
        }
        return icon
    }

    /// 按 Windows 设置应用检测阻断、可见跳过、寻敌和前后延时。
    private func findEndOfFight(_ options: Options, afterSwitch: Bool = false) async throws -> Bool {
        if let native {
            lastCheck = .now
            try await native.refresh()
            return false
        }
        overlay.hide()
        skillOverlay.hide()
        let finish = options.finish
        lastCheck = .now
        guard lastCheck - battleStarted >= finish.blockAtStart else { return false }
        status("自动战斗 · 正在检查战斗结束")
        let frame = try await inspect()
        guard frame.playable else { return false }
        if finish.skipWhileEnemyVisible && frame.target != nil && visibleSkips < 5 {
            visibleSkips += 1
            return false
        }
        visibleSkips = 0
        let delay = afterSwitch ? .milliseconds(50) : finish.delay(after: activeAvatar)
        if !finish.turnToFindEnemy {
            try await pause(delay)
            guard try await inspect().playable else { return false }
            return try await verifyPartySetup(finish)
        }

        if try await engageSearchTarget(frame) {
            searchMisses = 0
            return false
        }
        // 原版先尝试编队探测，只有尚未脱战时才完整旋转搜索。
        try await pause(delay)
        guard try await inspect().playable else { return false }
        if try await verifyPartySetup(finish) {
            searchMisses = 0
            return true
        }
        switch try await searchForEnemy(options, startingWith: inspect()) {
        case .foundEnemy:
            searchMisses = 0
            return false
        case .unavailable:
            return false
        case .missed:
            searchMisses += 1
        }
        if try await verifyPartySetup(finish) {
            searchMisses = 0
            return true
        }
        if limitSearchMisses && searchMisses >= CombatSearchPattern.consecutiveMissLimit { throw SearchLimit() }
        return false
    }

    /// 使用原版分档的扫描节奏，找到敌人或离开可操作画面时立即停止转动。
    private func searchForEnemy(_ options: Options, startingWith initial: Frame) async throws -> SearchResult {
        guard initial.playable else { return .unavailable }
        if try await engageSearchTarget(initial) { return .foundEnemy }
        let pattern = CombatSearchPattern(speed: options.finish.rotationSpeed, consecutiveMisses: searchMisses)
        let bounds = try game.combatDrawingBounds()
        if pattern.shouldRecenter {
            let release = try game.beginCombatInput(.mouse(2))
            do {
                defer { game.release(release) }
                try await pause(.milliseconds(55))
            }
            try await pause(.milliseconds(500))
        }
        status("自动战斗 · 旋转寻找敌人")
        for step in 0..<pattern.steps {
            try game.checkCombatInput()
            let offset = pattern.offset(at: step, width: bounds.width, height: bounds.height)
            try game.rotate(dx: offset.x, dy: offset.y)
            try await Task.sleep(for: pattern.interval)
            let frame = try await inspect()
            guard frame.playable else { return .unavailable }
            if try await engageSearchTarget(frame) { return .foundEnemy }
        }
        return .missed
    }

    /// 普通血条用于确定朝向与接近距离，屏幕上方的固定血条只用于确认敌人存在。
    private func engageSearchTarget(_ frame: Frame) async throws -> Bool {
        guard let bar = frame.targetBounds, let image = lastCombatImage else { return false }
        guard bar.y >= 0.095 else { return true }
        try await faceTarget(bar.center)
        let scale = min(Double(image.width) / 1920, 1)
        if let advance = CombatSearchPattern.approachDuration(x: bar.center.x, y: bar.center.y,
                                                              barHeight: bar.height * Double(image.height) / scale) {
            try await inspectAndAdvance(for: advance)
        }
        return true
    }

    private func inspectAndAdvance(for duration: Duration) async throws {
        // 朝向改变后重新确认血条仍在画面中，再短按前进。
        let frame = try await inspect()
        if frame.playable, let bar = frame.targetBounds, bar.y >= 0.095, abs(bar.center.x - 0.5) <= 0.20 {
            try await game.key(kVK_ANSI_W, duration)
        }
    }

    private func seek(_ frame: Frame, options: Options) async throws {
        let now = ContinuousClock.now
        guard now - lastSeek >= options.targetInterval else { return }
        lastSeek = now
        guard frame.playable else { return }
        if let region = try await targetRegion(frame, mode: options.damageMode) {
            lostTargetAt = nil
            try await showAndFace(region, draw: options.drawRecognition, settle: false)
        } else {
            overlay.hide()
            if lostTargetAt == nil { lostTargetAt = now }
            if let since = lostTargetAt, now - since >= options.targetLostDelay {
                try game.checkCombatInput()
                try game.rotate(dx: 15 + options.finish.rotationSpeed * 6)
            }
        }
    }

    private func combatFrameDue(_ options: Options, at now: ContinuousClock.Instant) -> Bool {
        (options.targetEnemies && now - lastSeek >= options.targetInterval)
            || (options.pickDuringCombat && pick != nil && now >= nextBattlePickup)
    }

    /// 在按键已释放的出招间隔处理脚下提示，拾取与索敌复用当前帧。
    private func serviceCombatFrame(_ frame: Frame, options: Options) async throws {
        if options.pickDuringCombat, .now >= nextBattlePickup, let pick {
            if frame.playable, let image = lastCombatImage { _ = try await pick(image) }
            nextBattlePickup = .now + .milliseconds(250)
        }
        if options.targetEnemies { try await seek(frame, options: options) }
    }

    private func targetRegion(_ frame: Frame, mode: DamageMode) async throws -> CombatDetectionOverlay.Region? {
        guard frame.playable else { return nil }
        // 传奇敌人的血条可能固定在屏幕顶部，改用伤害数字定位。
        if let region = frame.targetBounds, region.y >= 0.085 { return region }
        guard let image = lastCombatImage else { return nil }
        switch mode {
        case .disabled: return nil
        case .color:
            return try await worker.recognize(CombatDetectionOverlay.Region?.self, command: .combatDamage, image: image)
        case .ocr: return try await damageReader.find(in: image)
        }
    }

    private func showAndFace(_ region: CombatDetectionOverlay.Region, draw: Bool, settle: Bool = true) async throws {
        if draw { overlay.show(region, within: try game.combatDrawingBounds()) }
        try await faceTarget(region.center, adjustPitch: true, settle: settle)
    }

    private func faceTarget(_ target: MapScreenPoint, adjustPitch: Bool = false, settle: Bool = true) async throws {
        let movement = Int(((target.x - 0.5) * 280).rounded())
        let pitch = adjustPitch ? Int(((target.y - 480.0 / 1080) * 120).rounded()) : 0
        guard abs(movement) >= 10 || abs(pitch) >= 10 else { return }
        try game.checkCombatInput()
        try game.rotate(dx: movement, dy: pitch)
        if settle { try await pause(.milliseconds(100)) }
    }

    /// 敌人暂时不可见时，用原版编队探测核验是否确实脱战。
    private func verifyPartySetup(_ options: AutoFightFinishOptions) async throws -> Bool {
        try game.checkCombatInput()
        var closeKey = kVK_ANSI_X
        let result: Result<Bool, Error>
        do {
            try await game.key(kVK_ANSI_L)
            let firstDelay = options.paimonCheck ? min(options.paimonDelay, options.probe) : options.probe
            try await Task.sleep(for: firstDelay)
            var frame = try await inspect()
            if options.paimonCheck && !frame.playable && !frame.partyOpen && !frame.partyLoading && options.probe > firstDelay {
                try await Task.sleep(for: options.probe - firstDelay)
                frame = try await inspect()
            }
            if frame.partyOpen { closeKey = kVK_Escape }
            result = .success(frame.partyLoading || frame.partyOpen)
        } catch {
            result = .failure(error)
        }
        // 即使战斗被取消，仍撤销本次发起的编队探测。失焦后 GameSession 会阻止新的按键。
        let key = closeKey
        let cleanup = Task { @MainActor in try await game.key(key) }
        let cleanupResult = await cleanup.result
        let finished = try result.get()
        try cleanupResult.get()
        try Task.checkCancellation()
        return finished
    }

    private func waitForPlayableFrame() async throws {
        guard native == nil else { throw MapRouteError("原生战斗不能等待截图。") }
        for _ in 0..<8 {
            if try await inspect().playable { return }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw MapRouteError("未识别到原神战斗界面，请返回可操控角色的画面。")
    }

    private func inspect() async throws -> Frame {
        let image = try await game.capture()
        let frame = try await worker.recognize(Frame.self, command: .combatTarget, image: image)
        lastCombatImage = image
        if !frame.playable {
            overlay.hide()
            skillOverlay.hide()
        }
        if frame.reviveCandidate,
           try await textReader.find(["复苏", "復甦", "Revival", "Revive"], in: image,
                                     region: CGRect(x: 0.13, y: 0.45, width: 0.74, height: 0.5)) != nil {
            throw Defeated()
        }
        sawEliteExperience = sawEliteExperience || frame.eliteExperience
        return frame
    }

    struct Swimming: LocalizedError {
        var errorDescription: String? { "检测到角色正在游泳，已停止战斗输入。" }
    }

    struct Defeated: LocalizedError {
        var errorDescription: String? { "检测到复苏界面，有角色被击败。" }
    }

    /// 没有路线战斗点时，沿用原版独立任务的道成林神像恢复点。
    func recoverWithoutWaypoint(from interruption: any Error, scene: MapRouteScene) async throws {
        guard native == nil else { throw interruption }
        let defeated = interruption is Defeated
        guard scene == .teyvat, defeated || interruption is Swimming else { throw interruption }
        status("自动战斗 · 前往七天神像恢复")
        let point = MapRoutePoint(x: 2296.4, y: -824.4)
        try await MapRouteTeleporter(game: game, worker: worker, scene: scene)
            .recoverFight(near: point, dismissRevival: defeated)
        status("已前往七天神像恢复，自动战斗已结束。")
    }

    private func checkSwimming(_ frame: Frame, enabled: Bool) async throws {
        guard enabled, frame.swimming else { return }
        try await Task.sleep(for: .milliseconds(800))
        if try await inspect().swimming { throw Swimming() }
    }

    private func collectAfterBattle(_ options: Options, allowPartySwitch: Bool) async throws {
        let loot = options.loot
        guard let pick, (loot.gather || loot.scan),
              loot.threshold < 2 || battleTurns >= loot.threshold else { return }
        try await waitForPlayableFrame()
        if loot.gather && loot.needEliteExperience && !sawEliteExperience {
            try await waitForEliteExperience()
        }
        let shouldGather = loot.gather && (!loot.needEliteExperience || sawEliteExperience)
        status("自动战斗 · 战后拾取")
        var restoreParty: String?
        let partyActions = MapGameActions(game: game, worker: worker)
        if shouldGather {
            if team.isEmpty {
                try? await loadParty(override: options.teamOverride)
                try Task.checkCancellation()
            }
            if allowPartySwitch && pickupSlot == nil && !loot.pickupParty.isEmpty,
               let original = try await partyActions.currentPartyName(), original != loot.pickupParty {
                try await partyActions.switchParty(named: loot.pickupParty)
                restoreParty = original
                selectedSlot = nil
                skillReadyAt.removeAll()
                comboBurstReady.removeAll()
                try? await loadParty(override: "")
                try Task.checkCancellation()
            }
        }

        let result: Result<Void, Error>
        do {
            if shouldGather, let slot = pickupSlot, let name = team[slot - 1]?.name {
                try await gatherDrops(slot: slot, name: name, secondGather: loot.secondGather, pick: pick)
            }
            if loot.scan {
                try await CombatLootTask(game: game, worker: worker, pick: pick).scan(for: loot.scanLength)
            }
            result = .success(())
        } catch {
            result = .failure(error)
        }
        if let restoreParty, !Task.isCancelled {
            try await partyActions.switchParty(named: restoreParty)
        }
        try result.get()
        status("战斗和战后拾取已结束。")
    }

    /// 敌人倒下后经验值文字可能迟到，沿用原版约 1.1 秒的观察窗口。
    private func waitForEliteExperience() async throws {
        status("自动战斗 · 等待精英经验提示")
        let deadline = ContinuousClock.now + .milliseconds(1100)
        while !sawEliteExperience && .now < deadline {
            try await pause(min(.milliseconds(100), max(.zero, deadline - .now)))
            _ = try await inspect()
        }
    }

    private var pickupSlot: Int? {
        for name in ["枫原万叶", "琴"] {
            if let index = team.firstIndex(where: { $0?.name == name }) { return index + 1 }
        }
        return nil
    }

    private func gatherDrops(slot: Int, name: String, secondGather: Bool,
                             pick: (CGImage) async throws -> Bool) async throws {
        if name == "枫原万叶" && !secondGather && slot == selectedSlot,
           skillReadyAt[slot].map({ $0 - .now > .seconds(3) }) == true { return }
        try await switchSlot(slot)
        let attempts = name == "琴" && secondGather ? 2 : 1
        for _ in 0..<attempts {
            if let ready = skillReadyAt[slot], ready > .now { try await pause(ready - .now) }
            let script: String
            if name == "枫原万叶" {
                script = "当前角色 e(hold), attack(1.2), wait(1.5)"
            } else {
                let sweep = String(repeating: "moveby(500,0),wait(0.1),", count: 36)
                script = "当前角色 click(middle),keydown(E),wait(0.4)," + sweep +
                    "moveby(1000,3500),wait(1.8),keyup(E),wait(0.3),click(middle)"
            }
            _ = try await execute(MapCombatCommands.parse(script), round: 1, options: nil)
            if try await recordCooldown() == nil { noteSkill(slot: slot) }
            if try await pick(game.capture()) { return }
        }
    }

    /// 条件策略每轮只执行第一项满足条件的动作，再按最新画面重新求值。
    private func executeConditional(_ strategy: ConditionalCombatStrategy, party: Set<String>,
                                    options: Options) async throws {
        let choices = strategy.choices.filter { $0.character.map(party.contains) ?? true }
        guard !choices.isEmpty else { throw MapRouteError("当前队伍没有可执行此 JSON 策略的角色。") }
        let expressions = choices.map(\.expression).joined(separator: " ").lowercased()
        if native != nil {
            guard !expressions.contains("q-ready"), !strategy.actions.contains(where: \.ensureCast) else {
                throw MapRouteError("Faritone 没有爆发就绪或动作成功回执，无法执行该条件策略。")
            }
            for commands in strategy.preActions + strategy.actions.map(\.commands) {
                _ = try FaritoneCombat.compile(commands)
            }
        }
        let start = ContinuousClock.now
        lastCheck = start
        for commands in strategy.preActions {
            _ = try await execute(commands, round: 1, options: nil)
            try await pause(.milliseconds(300))
        }
        var actionNames: [String]? = strategy.actions.map(\.name).filter { !$0.isEmpty }
        var completed: ConditionalCombatStrategy.Evaluation.Completed?
        var round = 0
        while true {
            guard try await prepareTurn(options) else {
                try await Task.sleep(for: .milliseconds(200))
                continue
            }
            let skills: Skills
            if let native {
                let state = try await native.sample()
                if expressions.contains("low-hp"), state.active?.health.ratio == nil {
                    throw MapRouteError("缺少原生生命值。")
                }
                if expressions.contains("e-ready") || expressions.contains("e-cd") {
                    for member in state.members {
                        guard let cd = member.game_skill_seconds else { throw MapRouteError("缺少原生战技冷却。") }
                        skillReadyAt[member.slot] = .now + .seconds(cd)
                    }
                }
                skills = Skills(activeSlot: state.active_slot.map { $0 - 1 }, burstReady: [], lowHealth: state.canRecover)
            } else {
                let image = try await game.capture()
                skills = try await worker.recognize(Skills.self, command: .combatSkills, image: image)
            }
            if let active = skills.activeSlot { selectedSlot = active + 1 }
            let now = ContinuousClock.now
            func name(at slot: Int) -> String? { team.indices.contains(slot - 1) ? team[slot - 1]?.name : nil }
            var cooldown: [String: Double] = [:]
            for (slot, ready) in skillReadyAt {
                if let name = name(at: slot) { cooldown[name.lowercased()] = max(0, seconds(ready - now)) }
            }
            let snapshot = ConditionalCombatStrategy.Evaluation.Snapshot(
                time: seconds(now - start), sinceCheck: seconds(now - lastCheck),
                active: selectedSlot.flatMap(name(at:)), party: party.sorted(),
                burstReady: skills.burstReady.compactMap { name(at: $0) }, skillCooldown: cooldown,
                lowHealth: skills.lowHealth)
            let id = try await worker.chooseCombatAction(.init(actionNames: actionNames, choices: choices,
                                                               state: snapshot, lastAction: completed))
            actionNames = nil
            completed = nil
            guard let id, strategy.actions.indices.contains(id) else {
                try await pause(.milliseconds(200))
                continue
            }
            let action = strategy.actions[id]
            if options.detectFinish && options.finish.shouldCheck(since: .now - lastCheck, after: activeAvatar) {
                let oldSlot = selectedSlot
                if options.finish.afterSwitch, let name = action.character,
                   let index = team.firstIndex(where: { $0?.name == name }) {
                    try await switchSlot(index + 1)
                }
                if try await findEndOfFight(options, afterSwitch: selectedSlot != oldSlot) { break }
            }
            round += 1
            status(action.name.isEmpty ? "\(strategy.title) · 第 \(round) 个动作" : "\(strategy.title) · \(action.name)")
            if try await execute(action.commands, round: round, options: options) { break }
            if action.ensureCast {
                for _ in 0..<5 {
                    try await pause(.milliseconds(120))
                    if try await recordCooldown() != nil { break }
                    if try await execute(action.commands, round: round, options: options) {
                        status("已检测到战斗结束。")
                        return
                    }
                }
            }
            completed = .init(index: action.index, name: action.name, time: seconds(.now - start))
        }
        status("已检测到战斗结束。")
    }

    private func seconds(_ duration: Duration) -> Double {
        let value = duration.components
        return Double(value.seconds) + Double(value.attoseconds) / 1e18
    }

    /// 读取出战角色的冷却数字。无数字时由调用者决定是否等待、重试或采用内置 CD。
    private func recordCooldown() async throws -> Double? {
        guard let slot = selectedSlot else { return nil }
        let image = try await game.capture()
        let result = try await readCooldownNumber(image)
        if let result { noteSkill(slot: slot, measured: result) }
        return result
    }

    private func readCooldownNumber(_ image: CGImage) async throws -> Double? {
        guard let crop = MapRecognitionWorker.skillNumberImage(image) else { return nil }
        return try await worker.recognize(Double?.self, command: .skillCooldownNumber, image: crop)
    }

    private func recordComboSkill(slot: Int, usedAt: ContinuousClock.Instant, draw: Bool) async throws {
        guard team.indices.contains(slot - 1), let avatar = team[slot - 1] else { return }
        var measured: Double?
        if cooldownRules[avatar.name].map({ $0 > 0 }) != true {
            let image = try await game.capture()
            if let icon = try await inspectComboSkill(image, slot: slot, avatar: avatar, draw: draw),
               icon.code == "01", icon.cooldown {
                measured = try await readCooldownNumber(image)
            }
        }
        comboSkillCooldowns[slot, default: .init()].recordUse(at: usedAt)
        if let measured {
            comboSkillCooldowns[slot, default: .init()].confirmCooldown(measured, observedAt: .now)
        }
        noteSkill(slot: slot, measured: measured)
    }

    private var activeAvatar: String? {
        guard let slot = selectedSlot, team.indices.contains(slot - 1) else { return nil }
        return team[slot - 1]?.name
    }

    private func noteSkill(slot: Int, measured: Double? = nil) {
        guard team.indices.contains(slot - 1), let avatar = team[slot - 1] else { return }
        let override = cooldownRules[avatar.name].flatMap { $0 > 0 ? $0 : nil }
        guard let seconds = override ?? measured ?? avatar.skillCD,
              seconds.isFinite, (0...120).contains(seconds) else { return }
        skillReadyAt[slot] = .now + .seconds(seconds)
    }

    /// 等待角色切换反馈，避免在技能动画未结束时把下一条指令发给旧角色。
    private func switchSlot(_ slot: Int) async throws {
        if let native {
            selectedSlot = try await native.sample(slot: slot).active_slot
            return
        }
        guard slot != selectedSlot else { return }
        skillOverlay.hide()
        guard team.isEmpty || team.indices.contains(slot - 1) else {
            throw MapRouteError("游戏队伍没有第 \(slot) 个槽位。")
        }
        let initialHUD = try await partyHUD()
        if let initialHUD, initialHUD.slotCount > 0 {
            guard slot <= initialHUD.slotCount else { throw MapRouteError("当前游戏队伍没有可操控的第 \(slot) 槽。") }
            if initialHUD.activeSlot == slot - 1 {
                selectedSlot = slot
                return
            }
        }
        for _ in 0..<4 {
            try game.checkCombatInput()
            try await game.key(MapRouteOptions.slotKeys[slot - 1])
            try await pause(.milliseconds(230))
            let hud = try await partyHUD()
            if team.isEmpty && initialHUD == nil && hud == nil {
                selectedSlot = slot
                return
            }
            let active = hud?.activeSlot.map { $0 + 1 }
            if active == slot || (active == nil && manualTeam && initialHUD?.coOp != true && hud?.coOp != true) {
                selectedSlot = slot
                return
            }
        }
        selectedSlot = nil
        throw MapRouteError("原神没有切换到第 \(slot) 位角色。")
    }

    private func useGuardian(_ options: Options) async throws {
        guard let slot = options.guardianSlot, team.indices.contains(slot - 1) else { return }
        if skillReadyAt[slot].map({ $0 > .now }) != true {
            try await switchSlot(slot)
            let usedAt = ContinuousClock.now
            try await useSkill(hold: options.guardianHold ? .milliseconds(800) : .milliseconds(90), longPress: options.guardianHold)
            try await pause(.milliseconds(120))
            if usesComboSkills { try await recordComboSkill(slot: slot, usedAt: usedAt, draw: options.drawRecognition) }
            else if try await recordCooldown() == nil { noteSkill(slot: slot) }
        } else if options.guardianBurst, try await burstReady(in: slot) {
            try await switchSlot(slot)
            try await useRecognizedBurst(hold: .milliseconds(90))
        }
    }

    /// 只在需要长按或重击特化而队伍身份尚未读取时补做一次头像识别。
    private func avatarForSpecialAction() async throws -> String? {
        if let activeAvatar { return activeAvatar }
        if !team.isEmpty {
            selectedSlot = try await partyHUD()?.activeSlot.map { $0 + 1 }
        } else if !triedIdentifyActiveAvatar {
            triedIdentifyActiveAvatar = true
            if let hud = try await partyHUD(identify: true), let names = hud.team {
                team = names.map(Self.knownAvatar)
                selectedSlot = hud.activeSlot.map { $0 + 1 } ?? selectedSlot
            }
        }
        return activeAvatar
    }

    private func useSkill(hold: Duration, longPress: Bool) async throws {
        let special = longPress ? CombatAvatarAction.skill(for: try await avatarForSpecialAction()) : nil
        switch special {
        case .sweep:
            try game.checkCombatInput()
            try await game.holdSkillAndSweep()
        case .holdThreeSeconds, nil:
            let duration: Duration = special == .holdThreeSeconds ? .seconds(3) : hold
            let release = try game.beginCombatInput(.key(kVK_ANSI_E))
            defer { game.release(release) }
            try await pause(duration)
        }
    }

    private func useChargedAttack(hold: Duration, options: Options?, cursor: CGPoint?) async throws {
        let avatar = try await avatarForSpecialAction()
        let release = try game.beginCombatInput(.mouse(0), at: cursor)
        defer { game.release(release) }
        let deadline = ContinuousClock.now + hold
        let special = CombatAvatarAction.charge(for: avatar)
        switch special {
        case .continuousSpin, .segmentedSpin:
            let segmented = special == .segmentedSpin
            let interval: Duration = .milliseconds(segmented ? 25 : 50)
            var tick = -4
            while .now < deadline {
                try game.checkCombatInput()
                let offset = segmented ? CombatAvatarAction.segmentedOffset(at: tick) : (x: 110, y: 0)
                try game.rotate(dx: offset.x, dy: offset.y)
                try await pause(min(interval, max(.zero, deadline - .now)))
                tick = (tick + 1) % 100
            }
        case .trackAndCheckOverheat:
            try await trackSandroneCharge(until: deadline, options: options ?? .init())
        case nil:
            try await pause(max(.zero, deadline - .now))
        }
    }

    private func trackSandroneCharge(until deadline: ContinuousClock.Instant, options: Options) async throws {
        defer { overlay.hide() }
        let start = ContinuousClock.now
        var lastSeen = start
        var overheatFrames = 0
        while .now < deadline {
            let frame = try await inspect()
            guard frame.playable else { return }
            if .now - start >= .seconds(3), let image = lastCombatImage {
                let hot = try await worker.recognize(Bool.self, command: .sandroneOverheat, image: image)
                overheatFrames = hot ? overheatFrames + 1 : 0
                if overheatFrames >= 3 { return }
            }
            guard .now < deadline else { return }
            if let region = try await targetRegion(frame, mode: options.damageMode) {
                lastSeen = .now
                try await showAndFace(region, draw: options.drawRecognition)
            } else {
                overlay.hide()
                let lost = ContinuousClock.now - lastSeen
                let legendary = frame.targetBounds.map { $0.y < 0.085 } ?? false
                if !legendary && lost >= .milliseconds(1500) { return }
                if lost >= options.targetLostDelay {
                    try game.checkCombatInput()
                    try game.rotate(dx: 110)
                }
            }
            try await pause(min(options.targetInterval, max(.zero, deadline - .now)))
        }
    }

    /// 原生命令按角色和回合筛选。所有输入经插件确认松键，绝不回退系统事件。
    private func executeNative(_ native: FaritoneCombat, commands: [MapCombatCommands.Command],
                               round: Int, options: Options?) async throws {
        let available = commands.filter {
            if case .avatar(let name) = $0.target { return native.names.contains(name) }
            if case .slot(let slot) = $0.target { return native.names.indices.contains(slot - 1) }
            return true
        }
        guard !available.isEmpty else { throw MapRouteError("当前原生队伍没有可执行的策略角色。") }
        if options == nil, available.count != commands.count {
            throw MapRouteError("单次战斗脚本包含不在队伍中的目标。")
        }
        let steps = try FaritoneCombat.compile(available.filter { $0.runs(in: round) })
        let started = ContinuousClock.now
        var previous: Int?
        var skipped: Int?
        if steps.isEmpty { try await pause(.milliseconds(100)) }
        for step in steps {
            try await native.refresh()
            let requested: Int? = switch step.target {
            case .current: nil
            case .slot(let n): n
            case .avatar(let name): native.names.firstIndex(of: name).map { $0 + 1 }
            }
            if let options, let requested, previous != requested {
                battleTurns += 1
                skipped = nil
                let state = try await native.sample()
                if let guardSlot = options.guardianSlot, state.members.indices.contains(guardSlot - 1) {
                    guard let cd = state.members[guardSlot - 1].game_skill_seconds else { throw MapRouteError("盾奶位战技冷却未知。") }
                    if cd == 0 {
                        try await switchSlot(guardSlot)
                        try await native.press("E", .milliseconds(options.guardianHold ? 800 : 90), slot: guardSlot)
                        try await pause(.milliseconds(330))
                    }
                    if requested == guardSlot && (options.guardianSkip || options.guardianBurst) { skipped = requested }
                }
                if cooldownRules[native.names[requested - 1]] != nil {
                    guard let cd = state.members[requested - 1].game_skill_seconds else { throw MapRouteError("战技冷却未知。") }
                    if cd > 0 { skipped = requested }
                }
            }
            previous = requested
            if let skipped, skipped == requested { continue }
            if requested == nil { skipped = nil }
            let state = try await native.sample(slot: requested)
            guard let active = state.active else { throw MapRouteError("出战角色失效。") }
            let slot = active.slot
            selectedSlot = slot
            switch step.action {
            case .skill(let hold, let rule, let longPress):
                if rule != .none {
                    guard let cd = active.game_skill_seconds else { throw MapRouteError("无法读取战技冷却。") }
                    if cd > 0 {
                        if rule == .skip { continue }
                        try await pause(.seconds(cd))
                        try await native.refresh()
                        guard try await native.sample().active?.game_skill_seconds == 0 else { throw MapRouteError("战技仍未就绪。") }
                    }
                }
                let special = longPress ? CombatAvatarAction.skill(for: activeAvatar) : nil
                try await native.press("E", special == .holdThreeSeconds ? .seconds(3) : hold, slot: slot)
                try await pause(.milliseconds(100))
            case .burst(let hold): try await native.press("Q", hold, slot: slot)
            case .charge(let hold): try await native.press("MouseLeft", hold, slot: slot)
            case .attack(let length):
                let end = ContinuousClock.now + length
                repeat {
                    try await native.refresh()
                    try await native.press("MouseLeft", .milliseconds(65), slot: slot)
                    try await pause(.milliseconds(135))
                } while .now < end
            case .jump(let d): try await native.press("Space", d, slot: slot)
            case .dash(let d): try await native.press("ShiftLeft", d, slot: slot)
            case .nativeChord(let key, let pulses): try await native.chord(key, pulses: pulses, slot: slot)
            case .nativeHold(let key, let d): try await native.press(key, d, slot: slot)
            case .wait(let d): try await pause(d)
            case .atTime(let instant): try await pause(started + instant - .now)
            case .ready, .check: try await native.refresh()
            default: throw MapRouteError("未支持的原生战斗动作。")
            }
        }
    }

    /// 策略宏可以跨多个命令保留输入。正常结束、取消、超时和失焦都走同一条释放路径。
    private func execute(_ commands: [MapCombatCommands.Command], round: Int, options: Options?) async throws -> Bool {
        let started = ContinuousClock.now
        if let native {
            try await executeNative(native, commands: commands, round: round, options: options)
            return false
        }
        var held: [(input: CombatInput, release: CGEvent)] = []
        var recordedCursor: CGPoint?
        var lastCommandSlot: Int?
        var skippedSlot: Int?
        var lastBattleTurn: Int?
        defer { for (_, release) in held.reversed() { game.release(release) } }
        func press(_ input: CombatInput, for hold: Duration) async throws {
            guard !held.contains(where: { $0.input == input }) else { return }
            let release = try game.beginCombatInput(input, at: recordedCursor)
            defer { game.release(release) }
            try await pause(hold)
        }

        for command in commands where command.runs(in: round) {
            try game.checkCombatInput()
            let slot: Int?
            switch command.target {
            case .current: slot = nil
            case .slot(let value): slot = value
            case .avatar(let name):
                guard let index = team.firstIndex(where: { $0?.name == name }) else { continue }
                slot = index + 1
            }
            if let options, held.isEmpty {
                if combatFrameDue(options, at: .now) {
                    try await serviceCombatFrame(inspect(), options: options)
                }
                if let slot, slot != lastCommandSlot {
                    if lastCommandSlot != nil && options.detectFinish,
                       options.finish.shouldCheck(since: .now - lastCheck, after: activeAvatar),
                       try await findEndOfFight(options) { return true }
                    try await useGuardian(options)
                    skippedSlot = nil
                    if slot == options.guardianSlot && (options.guardianSkip || options.guardianBurst) {
                        skippedSlot = slot
                    } else if !usesComboSkills, team.indices.contains(slot - 1), let name = team[slot - 1]?.name,
                              cooldownRules[name] != nil, skillReadyAt[slot].map({ $0 > .now }) == true {
                        skippedSlot = slot
                    }
                }
            }
            lastCommandSlot = slot
            if let slot {
                if skippedSlot == slot { continue }
                try await switchSlot(slot)
            }
            if options != nil && lastBattleTurn != (selectedSlot ?? 0) {
                battleTurns += 1
                lastBattleTurn = selectedSlot ?? 0
            }
            switch command.action {
            case .skill(let hold, let cooldown, let longPress):
                if let ready = selectedSlot.flatMap({ skillReadyAt[$0] }), ready > .now {
                    if cooldown == .skip { continue }
                    if cooldown == .wait { try await pause(ready - .now, combat: held.isEmpty ? options : nil) }
                }
                let usedAt = ContinuousClock.now
                if held.isEmpty {
                    try await useSkill(hold: hold, longPress: longPress)
                } else {
                    try await press(.key(kVK_ANSI_E), for: hold)
                }
                if let selectedSlot {
                    if held.isEmpty {
                        try await pause(.milliseconds(100))
                        if usesComboSkills {
                            try await recordComboSkill(slot: selectedSlot, usedAt: usedAt,
                                                       draw: options?.drawRecognition == true)
                        } else if try await recordCooldown() == nil {
                            noteSkill(slot: selectedSlot)
                        }
                    } else {
                        if usesComboSkills {
                            comboSkillCooldowns[selectedSlot, default: .init()].recordUse(at: usedAt)
                        }
                        noteSkill(slot: selectedSlot)
                    }
                }
            case .burst(let hold):
                if let options, options.detectFinish, options.finish.turnToFindEnemy, options.finish.beforeBurst,
                   held.isEmpty, try await findEndOfFight(options) { return true }
                if held.isEmpty {
                    try await useRecognizedBurst(hold: hold)
                } else {
                    try await press(.key(kVK_ANSI_Q), for: hold)
                }
            case .attack(let length):
                let deadline = ContinuousClock.now + length
                repeat {
                    try await press(.mouse(0), for: .milliseconds(65))
                    try await pause(.milliseconds(135), combat: held.isEmpty ? options : nil)
                } while ContinuousClock.now < deadline
            case .charge(let hold):
                if held.isEmpty {
                    try await useChargedAttack(hold: hold, options: options, cursor: recordedCursor)
                } else {
                    try await press(.mouse(0), for: hold)
                }
            case .wait(let time): try await pause(time, combat: held.isEmpty ? options : nil)
            case .movement(let directions, let time):
                let inputs = directions.compactMap { CombatInput(named: String($0)) }
                var releases: [CGEvent] = []
                defer { for release in releases.reversed() { game.release(release) } }
                for input in Set(inputs) where !held.contains(where: { $0.input == input }) {
                    releases.append(try game.beginCombatInput(input))
                }
                try await pause(time)
            case .jump(let hold): try await press(.key(kVK_Space), for: hold)
            case .dash(let hold): try await press(.mouse(1), for: hold)
            case .ready: try await waitForPlayableFrame()
            case .check:
                if let options, options.detectFinish, held.isEmpty, try await findEndOfFight(options) {
                    return true
                }
            case .nativeHold, .nativeChord: throw MapRouteError("原生按键不能用于原版方案。")
            case .press(let input): try await press(input, for: .milliseconds(65))
            case .down(let input):
                if !held.contains(where: { $0.input == input }) {
                    held.append((input, try game.beginCombatInput(input, at: recordedCursor)))
                }
            case .up(let input):
                if let index = held.firstIndex(where: { $0.input == input }) {
                    game.release(held.remove(at: index).release)
                }
            case .moveBy(let x, let y): try game.rotate(dx: Int(x), dy: Int(y))
            case .scroll(let count): try game.combatScroll(count)
            case .atTime(let instant): try await pause(started + instant - .now)
            case .cursor(let x, let y):
                let location = try game.moveCombatPointer(to: CGPoint(x: x, y: y), held: held.map(\.input))
                recordedCursor = location
                for (input, release) in held {
                    if case .mouse = input { release.location = location }
                }
            case .recordedMovement(let x, let y, let heading):
                recordedCursor = nil
                let scale = game.combatWindowScale
                var dx = Int((Double(x) * scale).rounded())
                if let heading, (-360...360).contains(heading) {
                    let image = try await game.capture()
                    if let current = try await worker.recognize(Double?.self, command: .heading, image: image) {
                        let delta = Int(current.rounded()) - heading
                        let normalized = ((delta + 180) % 360 + 360) % 360 - 180
                        if abs(normalized) < 8 { dx -= normalized }
                    }
                }
                try game.checkCombatInput()
                try game.rotate(dx: dx, dy: Int((Double(y) * scale).rounded()))
            }
        }
        return false
    }

    /// 普通等待期间可以处理战斗帧。录制时序、已按住的键鼠和角色特化动作使用纯等待。
    private func pause(_ duration: Duration, combat options: Options? = nil) async throws {
        let deadline = ContinuousClock.now + duration
        while .now < deadline {
            try game.checkCombatInput()
            let now = ContinuousClock.now
            if native == nil, let options, deadline - now >= .milliseconds(100), combatFrameDue(options, at: now) {
                let frame = try await inspect()
                if .now < deadline { try await serviceCombatFrame(frame, options: options) }
            }
            try await Task.sleep(for: min(.milliseconds(50), max(.zero, deadline - .now)))
        }
    }
}
