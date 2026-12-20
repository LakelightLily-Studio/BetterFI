import AppKit

@main
enum FaritoneIPCChecks {
    @MainActor static func checkCooldown(_ sample: FaritoneAvatar) -> [FaritoneRouteTelemetry.HUDLabel] {
        guard let member = sample.active, let scene = sample.scene_id else { fatalError("缺少标签锚点") }
        func frame(_ seconds: [Double?], age: UInt64 = 0, sceneID: Int? = nil, slot: Int? = nil, replaceFirst: Bool = false) -> FaritoneAvatar {
            let active = slot ?? member.slot
            let rows = sample.members.map { row in
                let identity = replaceFirst && row.slot == 1 ? "MockReplacement" : row.identity
                return FaritoneAvatar.Member(slot: row.slot, name: row.name, identity: identity,
                    health: .init(source: .unavailable, current: nil, maximum: nil, ratio: nil, low: nil, alive: nil),
                    skill: row.slot == active ? .init(source: .hud, seconds: 12) : .init(source: .unavailable, seconds: nil),
                    game_skill_seconds: seconds[row.slot - 1], burst: row.burst)
            }
            return FaritoneAvatar(version: 2, ttl_ms: 250, uptime_ms: FaritoneAvatar.uptime - age, seq: 1000 - age,
                scene_id: sceneID ?? scene, active_slot: active, ready: true, actor: rows[active - 1].identity, reason: nil,
                token: nil, scope: sample.scope, active_slot_source: sample.active_slot_source, members: rows, gadget: nil, events: [])
        }
        func settings(hide: Bool) -> SkillCooldownSettings {
            UserDefaults.standard.register(defaults: ["SkillCooldown.Enabled": true, "SkillCooldown.HideWhenZero": hide])
            return SkillCooldownSettings()
        }
        let shown = settings(hide: false), hidden = settings(hide: true)
        let team = shown.gameLabels(for: sample)
        precondition(team.map(\.slot) == [1, 2, 3, 4] && team.map(\.text) == ["12.5", "6.2", "0.0", "?"])
        precondition(Set(team.map(\.y)).count == 4 && team.map(\.identity) == sample.members.map(\.identity))
        precondition(team[2].foreground == "B8E6C8FF" && team[2].size == 19 && team[2].dx == -4)
        precondition(team[3].foreground == team[0].foreground)
        precondition(hidden.gameLabels(for: sample).map(\.slot) == [1, 2, 4])
        let values: [Double?] = [14.5, 0, 6.2, 8.4]
        for slot in [2, 3, 4, 1] {
            let switched = shown.gameLabels(for: frame(values, age: UInt64(200 - 30 * slot), slot: slot))
            precondition(switched.map(\.text) == ["14.5", "0.0", "6.2", "8.4"])
        }
        let changed = hidden.gameLabels(for: frame([nil, 0.01, nil, 0], slot: 2, replaceFirst: true))
        precondition(changed.map(\.text) == ["?", "0.1", "?"] && changed.first?.identity == "MockReplacement")
        let unknown = frame([nil, nil, nil, nil], sceneID: scene + 1)
        precondition(hidden.gameLabels(for: unknown).map(\.text) == ["?", "?", "?", "?"])
        precondition(hidden.gameLabels(for: frame([0, 0, 0, 0])).isEmpty)
        precondition(shown.gameLabels(for: frame(values, age: 300)).isEmpty)
        precondition(shown.gameLabels(for: frame([0, 0, 601, 0])).isEmpty)
        return team
    }

    /// 本进程作为占位目标，所有检查都应在取帧、启动 helper 或发送输入之前失败。
    @MainActor static func checkNativeOnly() async throws {
        // 跳到最后一个长音中间，验证按下、续期、释放和取消。
        // 从临时曲库递归导入一整首短谱，检查连击、变速、收尾、无效文件与符号链接。
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let nested = folder.appendingPathComponent("子目录")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = nested.appendingPathComponent("回放.json")
        try Data(#"{"name":"短曲","bpm":120,"notes":"Z[4]Z[4]@[4](ADG)[4]Q[4]"}"#.utf8).write(to: file)
        try Data("{}".utf8).write(to: folder.appendingPathComponent("无效.json"))
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link.json"), withDestinationURL: file)
        let (tracks, failures) = InstrumentPlayer.scan(folder, output: "风物之诗琴")
        precondition(tracks.count == 2 && failures == 1 && tracks.contains { $0.name == "短曲" && $0.duration == 2500 })
        let score = try InstrumentScore.read(file)
        // 跟弹需要真实按下沿。提前按不跳拍，同一键要松开重按，错键只重置当前段。
        var guide = InstrumentGuide(InstrumentPlayer.demo, from: 0)
        let now = ContinuousClock.now
        guide.update(["A"], now: now)
        precondition(guide.early && guide.prompt == "Z" && guide.mistakes == 0)
        for key in "ZAQ" { guide.update([key], now: now) }
        guide.update(["Q"], now: now)
        precondition(guide.index == 3 && guide.lights.isEmpty)
        guide.update([], now: now)
        precondition(guide.lights == "Q")
        guide.update(["Q"], now: now)
        precondition(guide.prompt == "ZCB")
        guide.update(["B"], now: now)
        precondition(guide.prompt == "ZC" && guide.lights == "ZCB" && !guide.restartChord)
        guide.update([], now: now)
        precondition(guide.index == 4 && guide.lights == "ZCB" && guide.restartChord)
        guide.update([], now: now)
        precondition(!guide.restartChord)
        guide.update(Set("ZC"), now: now)
        precondition(guide.lights == "ZCB" && guide.prompt == "B")
        guide.update(["C"], now: now)
        precondition(guide.index == 4 && guide.restartChord && guide.lights == "ZCB")
        guide.update([], now: now)
        precondition(guide.prompt == "ZCB" && guide.mistakes == 0)
        guide.update(Set("ZCB"), now: now)
        precondition(guide.index == 5)
        guide.update(Set("ADG"), now: now)
        guide.update(["X"], now: now)
        precondition(guide.index == 5 && guide.mistakes == 1)
        for keys in ["ADG", "QET", "", "ZAQ"] { guide.update(Set(keys), now: now + .seconds(1)) }
        precondition(guide.finished)
        let closeNotes = InstrumentScore(id: file, name: "测试", author: "", instrument: "通用", format: "测试",
            frames: [.init(ms: 0, keys: "Z"), .init(ms: 25, keys: "ZA"), .init(ms: 26, keys: "ZAQ"),
                     .init(ms: 50, keys: "AQ"), .init(ms: 55, keys: "ZAQ")], duration: 100)
        let grouped = InstrumentGuide(closeNotes, from: 26)
        precondition(grouped.presses.count == 3 && grouped.index == 1 && grouped.prompt == "Q")
        // 未设置输出时使用谱面乐器，已保存的曲目选择优先。
        let player = InstrumentPlayer()
        let guitar = nested.appendingPathComponent("吉他.json")
        try Data(#"{"instrument":{"name":"「余音」"},"notes":"Z[4]"}"#.utf8).write(to: guitar)
        let guitarScore = try InstrumentScore.read(guitar)
        precondition(guitarScore.instrument == "余音" && InstrumentScore.defaultOutput(for: guitarScore.instrument) == "余音")
        let named = nested.appendingPathComponent("乐器.json")
        try Data(#"{"instrument":"悠可琴","notes":"Z[4]"}"#.utf8).write(to: named)
        player.tracks = InstrumentPlayer.scan(folder, output: nil).0
        // 与曲库点击使用相同的条目标识，避免 /var 与 /private/var 两种路径表示。
        guard let track = player.tracks.first(where: { $0.id.lastPathComponent == named.lastPathComponent }) else {
            fatalError("未扫描到指定乐器的曲谱")
        }
        player.select(track)
        precondition(player.preference.output == "悠可琴")
        precondition(InstrumentScore.defaultOutput(for: "未收录乐器") == "风物之诗琴")
        let remap = InstrumentScore.Mapping(notes: Array(InstrumentScore.Mapping.standard.reversed()), exact: true)
        let options = InstrumentScore.Options(profiles: ["镜花之琴": remap])
        let original = try InstrumentScore.read(track.id, options: options)
        let override = try InstrumentScore.read(track.id, output: "镜花之琴", options: options)
        precondition(original.frames.first?.keys == "Z" && override.frames.first?.keys == "U")
        var sequence = [String]()
        try await InstrumentPlayer.perform(score, from: 0, speed: 1.25, check: {}, progress: { _ in }) { keys in
            if sequence.last != keys { sequence.append(keys) }
        }
        precondition(sequence == ["Z", "", "Z", "", "ADG", "", "Q", ""] || sequence == ["Z", "", "Z", "", "ADG", "Q", ""])
        var events = [String]()
        try await InstrumentPlayer.perform(InstrumentPlayer.demo, from: 5400, check: {}, progress: { _ in }) {
            events.append($0)
        }
        precondition(events.first == "ZAQ" && events.filter { $0 == "ZAQ" }.count >= 2 && events.last == "")
        var count = 0
        do {
            try await InstrumentPlayer.perform(InstrumentPlayer.demo, from: 0, check: {
                if count > 0 { throw CancellationError() }
            }, progress: { _ in }) { _ in count += 1 }
            fatalError("取消没有停止按键")
        } catch is CancellationError { precondition(count == 1) }

        let originalBounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
        try MapGameSession.validateCombatWindow(originalBounds, captured: originalBounds, native: false)
        for changed in [originalBounds.offsetBy(dx: 40, dy: 20), originalBounds.insetBy(dx: 300, dy: 200)] {
            try MapGameSession.validateCombatWindow(changed, captured: originalBounds, native: true)
            do {
                try MapGameSession.validateCombatWindow(changed, captured: originalBounds, native: false)
                fatalError("识图战斗不能复用移动或缩放之前的截图")
            } catch is MapGameSession.WindowMoved {}
        }
        let game = MapGameSession(app: .current, nativeWindow: 0)
        do {
            _ = try await game.capture()
            fatalError("原生会话不应取得游戏截图")
        } catch let error as FaritoneRouteTelemetry.Failure {
            precondition(error.message.contains("识图"))
        }
        do {
            try await game.withRouteCapture { fatalError("原生会话不应启动窗口流") }
            fatalError("原生会话必须拒绝窗口流")
        } catch let error as MapRouteError { precondition(error.message.contains("识图")) }
        let worker = MapRecognitionWorker(scene: .teyvat, method: "SIFT", scheme: .faritone)
        do {
            try await worker.prepareMiniMapMask()
            fatalError("原生方案不应预热地图模型")
        } catch let error as MapRouteError { precondition(error.message.contains("禁止启动")) }
        let api = MapScriptGameAPI(game: game, controlScheme: .faritone, fightReference: "", fightOptions: .init(),
                                   combo: nil, status: { _ in }, pick: { _ in fatalError("脚本不能调用图像拾取") })
        var detector = FaritoneCombat.FinishDetector()
        let start = ContinuousClock.now
        for (seq, ms, engaged, expected) in [(1, 0, false, false), (2, 10, true, false), (3, 20, false, false),
                                             (3, 600, false, false), (4, 610, nil, false), (5, 620, false, false),
                                             (6, 1100, false, true)] as [(UInt64, Int, Bool?, Bool)] {
            let finished = try detector.observe(.init(sequence: seq, timestamp: seq, engaged: engaged, targetYawError: nil),
                                                at: start + .milliseconds(ms), enabled: true, delay: .milliseconds(400))
            precondition(finished == expected)
        }
        let held = try FaritoneCombat.compile(MapCombatCommands.parse("keydown(e),wait(0.3),keyup(e)"))
        precondition(held.count == 1 && held[0].action == .nativeHold("E", .milliseconds(300)))
        let builtin = URL(filePath: "../BetterGenshinImpact/User/AutoFight/群友分享/万能战斗策略（萌新推荐）.txt")
        let party = ["丝柯克", "芙宁娜", "爱可菲", "莫娜"]
        let lines = try String(contentsOf: builtin, encoding: .utf8).components(separatedBy: .newlines)
            .filter { party.contains(String($0.prefix(while: { !$0.isWhitespace }))) }
        let rotation = try FaritoneCombat.compile(MapCombatCommands.parse(lines.joined(separator: "\n")))
        precondition(rotation.contains { $0.action == .nativeHold("MouseMiddle", .milliseconds(65)) })
        precondition(rotation.contains { $0.action == .nativeChord("E", [
            .wait(.milliseconds(220)), .press("MouseLeft", .milliseconds(65)), .wait(.milliseconds(135)),
            .press("MouseMiddle", .milliseconds(65))]) })
        precondition(rotation.contains { $0.action == .nativeChord("S", [
            .press("E", .milliseconds(65)), .press("MouseLeft", .milliseconds(65)), .wait(.milliseconds(135)),
            .press("MouseLeft", .milliseconds(65)), .wait(.milliseconds(135))]) })
        for script in ["keydown(e),keydown(w),keyup(e)", "moveby(1,2)", "charge(4)", "walk(wa,1)"] {
            do {
                _ = try FaritoneCombat.compile(MapCombatCommands.parse(script))
                fatalError("不应执行不能精确表达的动作")
            } catch is MapRouteError {}
        }
        for command in ["game.setTime", "game.switchParty"] {
            do {
                _ = try await api.execute(command, json: "{}")
                fatalError("不应执行依赖识图的脚本动作")
            } catch let error as MapRouteError { precondition(error.message.contains(command)) }
        }
        await api.close()
    }

    @MainActor static func main() async throws {
        let arguments = CommandLine.arguments
        if arguments.dropFirst() == ["native-only"] {
            try await checkNativeOnly()
            return
        }
        guard arguments.count == 4, arguments[2].hasPrefix("/tmp/bfi-ipc-"),
              let pid = Int32(arguments[3]) else { fatalError("请使用 FaritoneIPCChecks.py 启动隔离测试") }
        let client = FaritoneRouteTelemetry(socketPath: arguments[2], token: nil)
        switch arguments[1] {
        case "native-combat":
            let ready = try await client.connectControl(expectedPID: pid, requiring: ["combat.action", "combat.state"])
            precondition(ready)
            let unknown = try await client.combatState()
            precondition(unknown.engaged == nil && unknown.targetYawError == nil)
            let observed = try await client.combatState()
            precondition(observed.engaged == true && observed.targetYawError == 30)
            try await client.combatInput("MouseLeft", milliseconds: 65) {}
            try await client.combatChord("E", pulses: [.wait(.milliseconds(220)), .press("MouseMiddle", .milliseconds(65))]) {}
            do {
                try await client.combatInput("Q", milliseconds: 90) {}
                fatalError("过期快照不能出招")
            } catch is FaritoneRouteTelemetry.Failure {}
            await client.close()
        case "guide":
            guard try await client.connectControl(expectedPID: pid, requiring: ["instrument.guide"]) else { fatalError("缺少琴键引导") }
            for chord in ["ZAQ", "Q", ""] { try await client.instrumentGuide(chord, check: {}) }
            await client.close()
        case let scenario where scenario.hasPrefix("instrument-profile-"):
            let name = String(scenario.dropFirst("instrument-profile-".count))
            precondition(InstrumentScore.instruments.contains(name))
            guard try await client.connectControl(expectedPID: pid, requiring: ["instrument.keys", "instrument.bag"]) else { fatalError("未连接背包接口") }
            try await client.equipInstrument(name, check: {})
            await client.close()
        case "instrument-z-busy", "instrument-z-cooldown", "instrument-z-changed", "instrument-z-transition", "instrument-z-timeout",
             "instrument-equip", "instrument-already", "instrument-bag-changed", "instrument-switch", "instrument-leave-invalid",
             "instrument-generic", "instrument-missing", "instrument-auto-close", "instrument-close-race", "instrument-wrong-page":
            guard try await client.connectControl(expectedPID: pid, requiring: ["instrument.keys", "instrument.bag"]) else { fatalError("未连接背包接口") }
            do {
                try await client.equipInstrument("风物之诗琴", check: {})
                precondition(["instrument-z-busy", "instrument-z-cooldown", "instrument-z-transition",
                              "instrument-equip", "instrument-already", "instrument-switch", "instrument-auto-close", "instrument-close-race"].contains(arguments[1]))
            } catch let error as MapRouteError {
                precondition(arguments[1] == "instrument-z-changed" && error.message.contains("未再次按 Z") ||
                             arguments[1] == "instrument-z-timeout" && error.message.contains("3 次") ||
                             arguments[1] == "instrument-bag-changed" && error.message.contains("场景已变化") ||
                             arguments[1] == "instrument-leave-invalid" && error.message.contains("回执无效") ||
                             arguments[1] == "instrument-wrong-page" && error.message.contains("页面已改变") ||
                             arguments[1] == "instrument-missing" && error.message.contains("风物之诗琴") && error.message.contains("改选") ||
                             arguments[1] == "instrument-generic" && error.message.contains("通用切换图标"))
            }
            await client.close()
        case "instrument-bg", "instrument-old", "instrument-wrong-mode":
            guard try await client.connectControl(expectedPID: pid, requiring: ["instrument.keys"]) else { fatalError("未连接乐器接口") }
            do {
                try await client.instrumentKeys("AF", background: true, check: {})
                precondition(arguments[1] == "instrument-bg")
                try await client.instrumentKeys("", background: true, check: {})
                try await client.instrumentKeys("Q", check: {})
                try await client.instrumentKeys("", check: {})
            } catch let error as MapRouteError {
                precondition(arguments[1] == "instrument-old" && error.message.contains("不支持后台") ||
                             arguments[1] == "instrument-wrong-mode" && error.message.contains("回执"))
            }
            await client.close()
        case "instrument", "instrument-rejected":
            guard try await client.connectControl(expectedPID: pid, requiring: ["instrument.keys"]) else { fatalError("未连接乐器接口") }
            do {
                try await client.instrumentKeys("", check: {})
                precondition(arguments[1] == "instrument")
                try await client.instrumentKeys("AZ", check: {})
                try await client.instrumentKeys("A", check: {})
                try await client.instrumentKeys("", check: {})
            } catch {
                precondition(arguments[1] == "instrument-rejected")
            }
            await client.close()
        case "integrated":
            let hud = FaritoneRouteTelemetry(socketPath: arguments[2], token: nil)
            try await hud.connectAvatar(expectedPID: pid, stream: true)
            try await hud.requireHUDLabels()
            try await Task.sleep(for: .milliseconds(120))
            guard let sample = try await hud.latestAvatar() else {
                fatalError("缺少标签锚点")
            }
            let labels = checkCooldown(sample)
            let renderer = try await hud.showLabels(labels)
            precondition(renderer == "ugui")
            let subset = try await hud.showLabels([labels[1], labels[3]])
            precondition(subset == "ugui")
            try await hud.clearLabel()
            await hud.close()
            try await client.start(expectedPID: pid, requiresPickup: true, requiresRoute: true)
            _ = try await client.waitForPosition()
            do {
                _ = try await client.navigate(to: MapRoutePoint(x: 16, y: 20), radius: 0.5, faceOnly: true) {}
                fatalError("缺少转向执行器时不应确认转向")
            } catch let error as FaritoneRouteTelemetry.Failure {
                precondition(error.message.contains("手动对准"))
            }
            try await client.openMap()
            try await client.openMap()
            guard let firstMenu = try await client.openRegionMenu(), firstMenu.open,
                  let regions = try await client.openRegionMenu(), regions.open else { fatalError("未读到地图区域列表") }
            do {
                try await client.selectRegion(["Mock A", "Mock B"], from: regions)
                fatalError("不应选择有歧义的区域")
            } catch let error as FaritoneRouteTelemetry.Failure {
                precondition(error.message.contains("唯一"))
            }
            try await client.selectRegion(["Mock B"], from: regions)
            let afterSelection = try await client.regionMenu()
            precondition(afterSelection?.open == false)
            let closed = try await client.closeMapIfSupported()
            precondition(closed)
            _ = try await client.waitForPosition()
            let target = MapTeleportCatalog.Destination(id: 814, name: "七天神像-水", country: "枫丹", type: "Goddess",
                                                        position: [4232.266, 490.37, 4541.794], tranPosition: nil)
            try await client.selectTeleport(target, target: MapRoutePoint(x: target.x, y: target.y), areas: ["Mock B"]) {}
            let returned = try await client.isPlayableHUD()
            precondition(returned)
            _ = try await client.waitForPosition()
            guard let previous = try await client.avatarState(), let current = try await client.avatarState() else {
                fatalError("角色快照不可用")
            }
            let submitted = try await client.activateFood(current, checkedAgainst: previous, revive: false)
            precondition(submitted)
            guard let party = try await client.avatarState() else { fatalError("缺少新令牌") }
            try await client.switchAvatar(2, in: party)
            let combat = FaritoneRouteTelemetry(socketPath: arguments[2], token: nil)
            let ready = try await combat.connectControl(expectedPID: pid, requiring: ["combat.action", "combat.state"])
            precondition(ready)
            try await combat.pressSkill(milliseconds: 35) {}
            await combat.close()
            let queued = try await client.interactWithOption(named: ["MockEntry"]) {}
            precondition(queued)
            for selected in [false, true] {
                let options = try await client.pickupOptions(wait: true, rules: 1)
                guard let option = options.first, option.selected == selected else { fatalError("选中状态错误") }
                let sent = try await client.take(option, expectedPID: pid)
                precondition(sent == selected)
            }
        case "fishing-panel", "fish-hud", "fish-hud-aim", "fish-hud-mismatch", "fish-hud-exit", "fish-transition", "fish-scene-change", "fish-prepare-bait":
            // 用单调时钟回放长时间没有上钩的情况，超时不能触发收竿或重抛。
            // 实机弹窗没有选中标记时，确认后仍按准备页装备的材料 ID 决定是否继续。
            var manual = FaritoneFishingProgress(bait: .fly, biteTimeout: .seconds(15))
            manual.accepted("select_bait")
            for (phase, item) in [(FaritoneFishing.Phase.bait, nil as Int?), (.prepare, 111023), (.prepare, 111026)] {
                let step = try manual.next(.init(phase: phase, selected_bait: item, controls: []))
                if item == 111026 { precondition(step == .press("start")) }
                else if case .wait = step {} else { fatalError("未核对装备就继续操作") }
            }
            var replay = FaritoneFishingProgress(bait: .current, biteTimeout: .seconds(15))
            let time = ContinuousClock.now
            replay.accepted("start", now: time)
            _ = try replay.mainHUD(.waiting, now: time)
            do {
                _ = try replay.mainHUD(.waiting, now: time + .seconds(15))
                fatalError("等待上钩没有超时")
            } catch let error as MapRouteError { precondition(error.message.contains("等待上钩超时")) }
            var settings = AutoFishingSettings()
            settings[.whole] = 15
            do {
                let result = try await client.runFishing(expectedPID: pid,
                    bait: ["fishing-panel", "fish-prepare-bait"].contains(arguments[1]) ? .fly : .current, settings: settings,
                    check: {}, report: { _ in })
                precondition(!arguments[1].hasPrefix("fish-hud") && arguments[1] != "fish-scene-change" && result.contains("已提交提竿") && result.contains("尚未确认渔获"))
            } catch let error as MapRouteError {
                switch arguments[1] {
                case "fish-hud-mismatch": precondition(error.message.contains("前方未找到"))
                case "fish-hud", "fish-hud-aim": precondition(error.message.contains("已恢复抛竿状态"))
                case "fish-hud-exit": precondition(error.message.contains("钓鱼动作栏已消失"))
                default: precondition(arguments[1] == "fish-scene-change" && error.message.contains("场景已改变"))
                }
            }
        case "fish-entry", "fish-changed", "fish-unknown", "fish-missing":
            do {
                let entered = try await client.enterFishing(expectedPID: pid) {}
                precondition(arguments[1] != "fish-missing" && entered == (arguments[1] == "fish-entry"))
            } catch let error as FaritoneRouteTelemetry.Failure {
                precondition(arguments[1] == "fish-missing" && error.message.contains("缺少钓鱼交互接口"))
            }
        case "gathering", "ambiguous":
            let ready = try await client.connectControl(expectedPID: pid, requiring: ["gathering.get_state", "gathering.execute"])
            precondition(ready)
            do {
                let queued = try await client.interactWithOption(named: ["测试交互"]) {}
                precondition(queued && arguments[1] == "gathering")
            } catch let error as FaritoneRouteTelemetry.Failure {
                precondition(arguments[1] == "ambiguous" && error.message.contains("唯一"))
            }
        case "combat":
            let ready = try await client.connectControl(expectedPID: pid, requiring: ["combat.action", "combat.state"])
            precondition(ready)
            try await client.pressSkill(milliseconds: 35) {}
        case "map":
            let missing = try await client.mapView(expectedPID: pid)
            guard case nil = missing else { fatalError("缺少原生投影时应返回空值") }
            let blocked = try await client.mapView(expectedPID: pid)
            guard case .hidden = blocked else { fatalError("阻塞页不应回退") }
            await client.close()
        case "toggle":
            let opened = try await client.toggleMap(expectedPID: pid)
            precondition(opened)
        case "landing", "wrong-height", "on-map", "left-hud":
            try await client.start(expectedPID: pid)
            let statue = MapTeleportCatalog.Destination(name: "七天神像-水", country: "枫丹", type: "Goddess",
                position: [4232.266, 490.37, 4541.794], tranPosition: [4226.2295, 490.4244, 4545.813])
            let current = try await client.existingLanding(at: statue)
            precondition((current != nil) == (arguments[1] == "landing"))
        case "delayed-regions":
            try await client.start(expectedPID: pid)
            guard let menu = try await client.openRegionMenu(), menu.names == ["Mock A", "Mock B"] else {
                fatalError("未恢复已展开的区域列表")
            }
            try await client.selectRegion(["Mock B"], from: menu)
        case "avatar":
            try await client.connectAvatar(expectedPID: pid, stream: true)
            try await Task.sleep(for: .milliseconds(150))
            let initial = try await client.latestAvatar()
            precondition(initial?.active_slot == 1 && initial?.token == nil)
            guard let state = try await client.avatarState() else { fatalError("缺少角色快照") }
            precondition(state.members[1].health.alive == nil && !state.canRecover)
            try await client.switchAvatar(2, in: state)
            do { try await client.switchAvatar(2, in: state); fatalError("令牌复用") }
            catch let error as FaritoneRouteTelemetry.Failure { precondition(error.message.contains("令牌")) }
            let current = try await client.avatarState()
            precondition(current?.active_slot == 2)
            let unique = try await client.verifyPartyLabel("Mock B")
            let duplicate = try await client.verifyPartyLabel("Mock A")
            precondition(unique && !duplicate)
        case "pickup":
            let rules = try PickNameRules(resources: URL(filePath: "bin/BetterFI.app/Contents/Resources"))
            let filter = PickNameFilter(enabled: false, mode: .whitelist, rules: rules,
                                        excludedNames: "测试甲", allowedNames: "测试甲,测试乙,我在此处的声望")
            try await client.startPickup(expectedPID: pid)
            for attempt in 0...2 {
                let options = try await client.pickupOptions(wait: true, rules: 1)
                let choice = options.first { filter.decideNative($0.name).shouldPick }
                guard let choice, choice.name == "测试乙" else { fatalError("候选误选") }
                let sent = try await client.take(choice, expectedPID: pid)
                precondition(sent == (attempt == 2))
            }
        case "ground-steer", "ground-legacy", "ground-wide", "glide-steer":
            try await client.start(expectedPID: pid, requiresRoute: true)
            var run = MapRoutePoint(x: 15, y: 23)
            run.moveMode = "run"
            var fly = run
            fly.moveMode = "fly"
            precondition(run.faritoneRadius(before: run) == 0.1)
            precondition(run.faritoneRadius(before: fly) == 4)
            precondition(fly.faritoneRadius(before: run) == 4)
            var walk = MapRoutePoint(x: 12, y: 15)
            precondition(walk.faritoneRadius(before: fly) == 4)
            precondition(walk.faritoneRadius(before: run) == 0.1)
            walk.moveMode = "dash"
            precondition(walk.faritoneRadius(before: nil) == 0.1)
            let flying = arguments[1] == "glide-steer"
            let point = flying ? fly : run
            let travel = FaritoneRouteTelemetry.Traversal(enterOnly: flying, sprintUntil: flying ? nil : 20) { _ in nil }
            do {
                let final = try await client.navigate(to: point, radius: point.faritoneRadius(before: nil),
                                                      faceOnly: false, traversal: travel) {}
                precondition(arguments[1] != "ground-wide" && final.x == (flying ? 18.5 : 15.05))
            } catch let error as FaritoneRouteTelemetry.Failure {
                precondition(arguments[1] == "ground-wide" && error.message.contains("停稳"))
            }
        case "goal", "goal-short":
            try await client.start(expectedPID: pid, requiresPickup: true, requiresRoute: true)
            let route = try MapRoute(data: Data(#"{"info":{"name":"甜甜花-8个"},"positions":[{"x":15,"y":23,"point_ext_params":{"pickup_count":2}},{"x":15,"y":24},{"x":15,"y":25,"pickup_counts":{"甜甜花":2,"薄荷":1}}]}"#.utf8))
            let point = route.points[0]
            precondition(point.pickupGoal(allowed: ["甜甜花"]) == ["甜甜花":2])
            precondition(route.points[1].pickupGoal(allowed: ["甜甜花"]).isEmpty)
            precondition(route.points[2].pickupGoal(allowed: ["甜甜花"]).isEmpty)
            precondition(route.points[2].pickupGoal(allowed: ["甜甜花","薄荷"]).count == 2)
            do {
                let final = try await client.navigate(to: point, radius: 0.1, faceOnly: false, pickupNames: ["甜甜花"]) {}
                let byPickup = await client.arrivedByPickup
                precondition(arguments[1] == "goal" && byPickup && final.x == 16)
            } catch is FaritoneRouteTelemetry.Failure { precondition(arguments[1] == "goal-short") }
        case "route-pick-walk", "route-pick-run":
            let rules = try PickNameRules(resources: URL(filePath: "bin/BetterFI.app/Contents/Resources"))
            var route = MapRoute()
            for (title, item) in [("01-幽光星星-黎翡区-6个", "幽光星星"), ("02-甜甜花-蒙德-清泉镇-11个", "甜甜花"),
                                  ("04-风车菊-风起地3", "风车菊")] {
                route.name = title
                precondition(route.pickupNames(known: rules.whitelist) == [item])
            }
            route.name = "未命名路线"
            precondition(route.pickupNames(known: rules.whitelist).isEmpty)
            route.libraryPath = ["地方特产", "枫丹", "幽光星星", "作者@薄荷", "01.json"]
            let names = route.pickupNames(known: rules.whitelist)
            precondition(names == ["幽光星星"])
            let filter = PickNameFilter(enabled: false, rules: rules, allowedNames: "薄荷", routeNames: names)
            precondition(!filter.decideNative("薄荷").shouldPick && !filter.decide("甜甜花").shouldPick)
            precondition(filter.decideNative("幽光星星").shouldPick && filter.decide("幽光星星").shouldPick)
            precondition(!filter.decide("幽光星星", isExcludedIcon: true).shouldPick)
            let explicit = try MapRoute(data: Data(#"{"positions":[],"config":{"pickup_names":["甜甜花","薄荷"]}}"#.utf8))
            precondition(explicit.pickupNames(known: []) == ["薄荷", "甜甜花"])
            let disabled = try MapRoute(data: Data(#"{"positions":[],"config":{"pickup_names":["甜甜花"],"realtime_triggers":{"AutoPick":false}}}"#.utf8))
            precondition(disabled.pickupNames(known: rules.whitelist).isEmpty)
            try await client.start(expectedPID: pid, requiresPickup: true, requiresRoute: true)
            _ = try await client.waitForPosition()
            var point = MapRoutePoint(x: 15, y: 23)
            let running = arguments[1] == "route-pick-run"
            if running { point.moveMode = "run" }
            let travel = FaritoneRouteTelemetry.Traversal(enterOnly: false, sprintUntil: 20) { _ in nil }
            let final = try await client.navigate(to: point, radius: 0.5, faceOnly: false,
                                                  traversal: running ? travel : nil, pickupNames: names.sorted()) {}
            precondition(final.x == 15.125 && final.y == 23)
        case "traverse":
            try await client.start(expectedPID: pid, requiresRoute: true)
            try await client.requireTraversal(motion: true)
            _ = try await client.waitForPosition()
            let motion = try await client.currentMotion()
            precondition(motion == .gliding)
            precondition(FaritoneRouteTelemetry.Motion("MotionClimbJump") == .climbing)
            precondition(FaritoneRouteTelemetry.Motion("MotionNone") == nil)
            precondition(FaritoneRouteTelemetry.Motion(nil, jumpAction: "jump") == .jumpAvailable)
            precondition(FaritoneRouteTelemetry.Motion(nil, jumpAction: "glide") == .gliding)
            precondition(FaritoneRouteTelemetry.Motion("MotionClimb", jumpAction: "glide") == .climbing)
            precondition(FaritoneRouteTelemetry.Motion("MotionVehicleFly") == nil)
            let flight = FaritoneRouteTelemetry.Traversal(enterOnly: true, sprintUntil: nil) { _ in .jump }
            let final = try await client.navigate(to: MapRoutePoint(x: 15, y: 23), radius: 0.5,
                                                  faceOnly: false, traversal: flight) {}
            precondition(final.x == 15.125 && final.y == 23)
        case "navigation", "cancel":
            try await client.start(expectedPID: pid, requiresRoute: true)
            _ = try await client.waitForPosition()
            if arguments[1] == "navigation" {
                for (targetY, heading) in [(22.75, 90.0), (26.0, 270.0)] {
                    let turned = try await client.navigate(to: MapRoutePoint(x: 16, y: targetY), radius: 0.5, faceOnly: true) {}
                    precondition(abs(turned.heading - heading) <= 2 && turned.x == 16 && turned.y == 23)
                }
            }
            let drive = Task {
                try await client.navigate(to: MapRoutePoint(x: 15, y: 23), radius: 0.5, faceOnly: false) {}
            }
            if arguments[1] == "cancel" {
                try await Task.sleep(for: .milliseconds(300))
                drive.cancel()
                do { _ = try await drive.value; fatalError("未取消") } catch is CancellationError {}
            } else {
                let final = try await drive.value
                precondition(final.x == 15.125 && final.y == 23)
            }
        default: fatalError("未知用例")
        }
        await client.close()
    }
}
