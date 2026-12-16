import Foundation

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

    @MainActor static func main() async throws {
        let arguments = CommandLine.arguments
        guard arguments.count == 4, arguments[2].hasPrefix("/tmp/bfi-ipc-"),
              let pid = Int32(arguments[3]) else { fatalError("请使用 FaritoneIPCChecks.py 启动隔离测试") }
        let client = FaritoneRouteTelemetry(socketPath: arguments[2], token: nil)
        switch arguments[1] {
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
            let fallback = try await client.mapView(expectedPID: pid)
            guard case nil = fallback else { fatalError("缺少投影时未回到识图") }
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
