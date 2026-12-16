import Foundation
import CoreGraphics
import CoreText

/// 用原版仓库路线验证 JSON 往返，以及地图坐标与脚本入口的回归。
@main
struct MapRouteChecks {
    static func main() async throws {
        guard CommandLine.arguments.count == 4 else {
            throw MapRouteError("缺少原版示例路线、JavaScript 运行器或示例战斗策略路径。")
        }
        let original = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        var route = try MapRoute(data: original)
        let decoder = JSONDecoder()
        let source = try decoder.decode([String: MapRouteValue].self, from: original)
        let copy = try decoder.decode([String: MapRouteValue].self, from: route.encoded())
        precondition(source == copy, "路线 JSON 往返丢失字段。")
        precondition(route.mapName == "Teyvat" && route.points.first?.type == "teleport")
        route.name = "macOS 往返验证"
        route.points[0].action = "force_tp"
        let edited = try MapRoute(data: route.encoded())
        precondition(edited.name == route.name && edited.points[0].action == "force_tp")
        precondition(edited.points.dropFirst().map(\.fields) == route.points.dropFirst().map(\.fields))
        let originalJSON5 = Data("""
            {
              // 原版路线允许注释和尾随逗号
              "positions": [{"x": 42.2, "y": -13, }],
            }
            """.utf8)
        let legacy = try MapRoute(data: originalJSON5)
        precondition(legacy.points.first?.type == "path")
        precondition(legacy.points.first?.moveMode == "walk")
        try checkRouteSegments()
        try checkRouteLibrary()
        let bounds = MapScreenBounds(left: 210, right: 10, top: 90, bottom: -10)
        let projected = bounds.project(x: 160, y: 20)
        precondition(projected?.x == 0.25 && projected?.y == 0.7)
        try checkMapMask()
        let position = MapPlayerPosition(x: 10, y: 10, heading: 0, confidence: 1)
        precondition(position.bearing(to: MapRoutePoint(x: 9, y: 10)) == 0)
        precondition(position.bearing(to: MapRoutePoint(x: 10, y: 9)) == 90)
        for mode in ["fly", "run", "walk", "dash"] {
            for distance in [4.1, 30] {
                let steering = MapRouteSteering(mode: mode, distance: distance)
                precondition(steering.turnsWhileAdvancing)
                precondition(steering.movingTurnDelta(for: 7) == 0)
                precondition(steering.movingTurnDelta(for: -90) == -216)
                precondition(steering.movingTurnDelta(for: 180) == 250)
            }
        }
        let climbing = MapRouteSteering(mode: "climb", distance: 30)
        precondition(!climbing.turnsWhileAdvancing && climbing.movingTurnDelta(for: 90) == 0)
        let near = MapRouteSteering(mode: "walk", distance: 4.1)
        let far = MapRouteSteering(mode: "walk", distance: 30)
        precondition(near.forwardTimeout == .milliseconds(200) && far.forwardTimeout == .milliseconds(600))
        precondition(bounds.position(at: CGPoint(x: 0.25, y: 0.7)) == CGPoint(x: 160, y: 20))
        precondition(MapRouteCalibration.stablePosition([position, position]) == nil)
        precondition(MapRouteCalibration.stablePosition([position, position, position])?.x == 10)
        let shift = MapRouteCalibration.anchorOffset(from: position, to: CGPoint(x: 13, y: 6))
        precondition(shift == CGPoint(x: 3, y: -4))
        precondition(MapRouteCalibration.anchorOffset(from: position, to: CGPoint(x: 100, y: 90)) == nil)
        let calibration = MapRouteCalibration(offset: shift!, headingOffset: -10, cameraDegreesPerPixel: -0.25)
        let corrected = calibration.apply(to: position)
        precondition(corrected.x == 13 && corrected.y == 6 && corrected.heading == -10)
        precondition(MapRouteCalibration.angleDifference(2, 358) == 4)
        precondition(MapRouteCalibration.cameraGain(-18, 18, pixels: 72) == -0.25)
        precondition(far.movingTurnDelta(for: 45, cameraGain: calibration.cameraDegreesPerPixel) == -130)
        precondition(MapRouteCalibration.headingCorrection(-12, -10) == -11)
        precondition(MapRouteCalibration.headingCorrection(-12, 12) == nil)
        precondition(MapRouteCalibration.sprintAccelerated(walkSpeed: 8, sprintSpeed: 10))
        precondition(!MapRouteCalibration.sprintAccelerated(walkSpeed: 8, sprintSpeed: 8.8))
        try checkCapturePadding()
        let capturedWindow = CGRect(x: 25, y: 40, width: 1440, height: 900)
        let translatedWindow = capturedWindow.offsetBy(dx: 4, dy: -12)
        let resizedWindow = capturedWindow.insetBy(dx: 0, dy: 16)
        precondition(MapCaptureContent.matchesWindow(capturedWindow, translatedWindow, forScreenPosition: false))
        precondition(!MapCaptureContent.matchesWindow(capturedWindow, translatedWindow, forScreenPosition: true))
        precondition(!MapCaptureContent.matchesWindow(capturedWindow, resizedWindow, forScreenPosition: false))
        var readiness = MapCaptureContent.RouteWindowReadiness()
        let thumbnail = CGSize(width: 167, height: 170)
        let restored = CGSize(width: 1223, height: 870)
        let retina = CGSize(width: 2446, height: 1740)
        precondition(!readiness.observe(id: 7, size: thumbnail, pixels: thumbnail))
        precondition(!readiness.observe(id: 7, size: thumbnail, pixels: retina))
        precondition(!readiness.observe(id: 7, size: restored, pixels: retina))
        precondition(!readiness.observe(id: 7, size: nil, pixels: retina))
        precondition(!readiness.observe(id: 7, size: restored, pixels: retina))
        precondition(!readiness.observe(id: 8, size: restored, pixels: retina))
        precondition(readiness.observe(id: 8, size: restored, pixels: retina))
        precondition(!readiness.observe(id: 8, size: restored, pixels: restored))
        try await checkTeleportLabels()
        let combat = try MapCombatCommands.parse("2 e(hold),q; 当前角色 attack(1.3),wait(0.5)")
        precondition(combat.count == 4 && combat[0].target == .slot(2)
                     && combat[0].action == .skill(hold: .milliseconds(800), cooldown: .none, longPress: true)
                     && combat[2].target == .current)
        let sample = try String(contentsOfFile: CommandLine.arguments[3], encoding: .utf8)
        let sampleCommands = try MapCombatCommands.parse(sample)
        precondition(sampleCommands.contains { $0.action == .press(.mouse(2)) })
        let rounds = try MapCombatCommands.parse("钟离 round(1, 3-5), e(hold, fast) | walk(wd, 0.25), moveby(-70, 3)")
        precondition(rounds.count == 3 && rounds[0].target == .avatar("钟离")
                     && rounds[0].runs(in: 4) && !rounds[0].runs(in: 2) && rounds[1].runs(in: 2)
                     && rounds[1].action == .movement("wd", .milliseconds(250))
                     && rounds[2].action == .moveBy(x: -70, y: 3))
        for invalid in ["2 moveby(,2)", "钟离 wait(nan)", "5 attack", "当前角色 attack(3", "q,round(2),wait"] {
            precondition((try? MapCombatCommands.parse(invalid)) == nil)
        }
        try checkCombatFiles()
        try checkAvatarActions()
        checkCombatSearch()
        try checkComboSkillReadiness()
        try await checkBurstRetry()
        try checkGroupCombat()
        try checkComboPlan()
        try checkScript(executable: URL(fileURLWithPath: CommandLine.arguments[2]))
        print("原版路线 JSON、坐标轴、透明留边、战斗策略和 JavaScript 路线入口校验通过。")
    }

    private static func checkRouteSegments() throws {
        let route = try MapRoute(data: Data("""
            { "info": { "enable_monster_loot_split": true }, "positions": [
                { "x": 1, "y": 2, "point_ext_params": {
                    "misidentification": { "type": ["pathTooFar"], "handling_mode": "mapRecognition" }
                } },
                { "x": 3, "y": 4, "type": "teleport" },
                { "x": 5, "y": 6, "type": "target", "action": "fight",
                  "point_ext_params": { "enable_monster_loot_split": false, "monster_tag": "normal" } },
                { "x": 7, "y": 8, "type": "teleport" },
                { "x": 9, "y": 10, "type": "teleport" }
            ] }
            """.utf8))
        precondition(route.segments == [0..<1, 1..<3, 3..<4, 4..<5])
        precondition(MapRoute().segments.isEmpty)
        precondition(route.splitsMonsterLoot(at: route.points[2]) && route.points[2].splitsMonsterLoot == false)
        precondition(route.points[0].splitsMonsterLoot == nil)
        precondition(route.points[0].usesBigMapFallback(for: "pathTooFar"))
        precondition(!route.points[0].usesBigMapFallback(for: "unrecognized"))
        precondition(!route.points[1].usesBigMapFallback(for: "pathTooFar"))
    }

    private static func checkRouteLibrary() throws {
        let directory = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        let category = directory.appending(component: "矿物")
        try FileManager.default.createDirectory(at: category, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        for name in ["10.json", "2.json", "README.md", ".hidden.json"] {
            try Data().write(to: category.appending(component: name))
        }
        try FileManager.default.createSymbolicLink(at: directory.appending(component: "linked"), withDestinationURL: category)
        let tree = try MapRouteLibrary.tree(in: directory)
        precondition(tree.map(\.name) == ["矿物"] && tree[0].children?.map(\.name) == ["2", "10"])
        let catalog = try MapRouteRepository.decode(Data("""
            {
              "build": { "sourceCommit": "0000000000000000000000000000000000000001" },
              "indexes": [{"name": "pathing", "type": "directory", "children": [
                {"name": "矿物", "type": "directory", "children": [
                  {"name": "样例 #1.json", "type": "file", "author": "作者"},
                  {"name": "README.md", "type": "file"},
                  {"name": "../outside.json", "type": "file"}
                ]}
              ]}, {"name": "js", "type": "directory", "children": [{"name": "test.json", "type": "file"}]}]
            }
            """.utf8))
        precondition(catalog.entries.map(\.id) == ["矿物/样例 #1.json"] && catalog.entries.first?.author == "作者")
    }

    private static func checkComboSkillReadiness() throws {
        let now = ContinuousClock.now
        var status = CombatComboSkillCooldown()
        precondition(status.state(at: now, manual: nil) == .ready)
        status.recordUse(at: now)
        precondition(status.state(at: now + .seconds(8), manual: nil) == .unknown)
        precondition(status.state(at: now + .seconds(4), manual: 5) == .cooldown)
        precondition(status.state(at: now + .seconds(5), manual: 5) == .ready)
        status.confirmCooldown(6, observedAt: now + .seconds(2))
        precondition(status.state(at: now + .seconds(7), manual: nil) == .cooldown)
        precondition(status.state(at: now + .seconds(8), manual: nil) == .ready)
        status.confirmOriginalReady(at: now + .seconds(3))
        precondition(status.state(at: now + .seconds(3), manual: nil) == .ready)
        precondition(status.state(at: now + .seconds(3), manual: 5) == .cooldown)
        status.recordUse(at: now + .seconds(4))
        precondition(status.state(at: now + .seconds(12), manual: nil) == .unknown)
        let json = Data("""
        {"slot":2,"avatar":"Xiangling","code":"02","cooldown":false,"bounds":{"x":0.86,"y":0.89,"width":0.04,"height":0.07}}
        """.utf8)
        let icon = try JSONDecoder().decode(CombatComboSkillIcon.self, from: json)
        precondition(icon.belongs(to: "xiangling", in: 2))
        precondition(!icon.belongs(to: "Xingqiu", in: 2) && !icon.belongs(to: "Xiangling", in: 1))
        precondition(!icon.isReady(allowVariant: false) && icon.isReady(allowVariant: true))
    }

    @MainActor
    private static func checkBurstRetry() async throws {
        var inputCount = 0
        var waits: [Duration] = []
        try await retryBurstWhileReady(pauseAfterCast: .milliseconds(1500),
            press: { inputCount += 1 }, observe: { inputCount < 3 }, wait: { waits.append($0) })
        precondition(inputCount == 3)
        precondition(waits == [.milliseconds(200), .milliseconds(200), .milliseconds(200), .milliseconds(1500)])
        inputCount = 0
        waits = []
        try await retryBurstWhileReady(pauseAfterCast: .milliseconds(1500),
            press: { inputCount += 1 }, observe: { true }, wait: { waits.append($0) })
        precondition(inputCount == 10 && waits == Array(repeating: .milliseconds(200), count: 10))
        let cancelled = Task { @MainActor in
            try await retryBurstWhileReady(pauseAfterCast: .milliseconds(1500),
                press: { inputCount += 1 }, observe: { true }, wait: { _ in })
        }
        cancelled.cancel()
        do {
            try await cancelled.value
            preconditionFailure("取消后仍发送爆发输入。")
        } catch is CancellationError {
            precondition(inputCount == 10)
        }
    }

    private static func checkCombatSearch() {
        let first = CombatSearchPattern(speed: 1, consecutiveMisses: 0)
        let level = CombatSearchPattern(speed: 12, consecutiveMisses: 2)
        let down = CombatSearchPattern(speed: 13, consecutiveMisses: 3)
        precondition(first.steps == 45 && first.interval == .milliseconds(100))
        precondition(level.steps == 15 && level.interval == .milliseconds(25))
        precondition(down.steps == 13 && down.interval == .milliseconds(4))
        precondition(first.offset(at: 0, width: 1920, height: 1080).x == 320)
        precondition(first.offset(at: 2, width: 1920, height: 1080).y == 154)
        precondition(first.offset(at: 3, width: 1920, height: 1080).y == 0)
        precondition(level.offset(at: 0, width: 1280, height: 800).y == 0 && !level.shouldRecenter)
        precondition(down.offset(at: 0, width: 1280, height: 800).y == -160 && down.shouldRecenter)
        precondition(CombatSearchPattern.approachDuration(x: 0.5, y: 0.4, barHeight: 5) == .seconds(1))
        precondition(CombatSearchPattern.approachDuration(x: 0.62, y: 0.4, barHeight: 8) == .milliseconds(100))
        precondition(CombatSearchPattern.approachDuration(x: 0.5, y: 0.08, barHeight: 7) == nil)
        precondition(CombatSearchPattern.approachDuration(x: 0.15, y: 0.4, barHeight: 5) == nil)
    }

    private static func checkGroupCombat() throws {
        let data = Data("""
        {"strategy":"随队匹配","teamNames":"钟离","detectFinish":false,"pickup":true}
        """.utf8)
        let decoder = JSONDecoder()
        var group = try decoder.decode(MapDispatchGroup.Combat.self, from: data)
        precondition(group.advanced == nil && !group.detectFinish && group.teamNames == "钟离")
        var values = AutoFightConfiguration.Advanced(timeout: 45, targetEnemies: true, toggles: [:], fields: [:], numbers: [:])
        values[.skipWhileVisible] = true
        values[.rotateSearch] = true
        precondition(values[.rotateSearch] && !values[.skipWhileVisible])
        values[.targetingInterval] = 10
        precondition(values[.targetingInterval] == 30)
        values[.cooldownRules] = "钟离,12"
        group.advanced = values
        let decoded = try decoder.decode(MapDispatchGroup.Combat.self, from: JSONEncoder().encode(group))
        precondition(decoded == group && decoded.advanced?[.cooldownRules] == "钟离,12")
    }

    private static func checkAvatarActions() throws {
        let skill = try MapCombatCommands.parse("e(hold),e(0.8)")
        precondition(skill[0].action == .skill(hold: .milliseconds(800), cooldown: .none, longPress: true))
        precondition(skill[1].action == .skill(hold: .milliseconds(800), cooldown: .none))
        precondition(CombatAvatarAction.skill(for: "纳西妲") == .sweep)
        precondition(CombatAvatarAction.skill(for: "坎蒂丝") == .holdThreeSeconds)
        precondition(CombatAvatarAction.charge(for: "那维莱特") == .continuousSpin)
        precondition(CombatAvatarAction.charge(for: "恰斯卡") == .segmentedSpin)
        precondition(CombatAvatarAction.charge(for: "桑多涅") == .trackAndCheckOverheat)
        precondition(CombatAvatarAction.charge(for: "钟离") == nil)
        precondition(CombatAvatarAction.segmentedOffset(at: 40).y == 100)
        precondition(CombatAvatarAction.segmentedOffset(at: 72).y == 250)
    }

    private static func checkComboPlan() throws {
        let tree = """
            {"main":{"type":"selector","children":[{"type":"skillThenActions","avatar":"钟离","hold":true,
             "count":2,"children":[{"type":"attack","avatar":"钟离"}]},{"type":"isBurstReady","avatar":"钟离"}]},
             "fallback":{"type":"charge","avatar":"钟离"},"manualCooldowns":{"钟离":12}}
            """
        let envelope = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": tree]]]])
        let payload = try AutoComboPlanner.planData(in: envelope, provider: .openAI)
        let plan = try AutoComboPlan(data: payload, party: ["钟离"])
        precondition(plan.manualCooldowns["钟离"] == 12 && plan.text.contains("兜底树"))
        if case .group(.selector, let branches) = plan.main {
            precondition(branches.count == 2)
        } else {
            preconditionFailure("连招策略缺少选择节点。")
        }
        precondition((try? AutoComboPlan(data: payload, party: ["琴"])) == nil)
        let invalid = tree.replacingOccurrences(of: "\"charge\"", with: "\"keypress\"")
        precondition((try? AutoComboPlan(data: Data(invalid.utf8), party: ["钟离"])) == nil)

        var gateway = AutoComboGatewayTree(party: ["钟离"], fallback: false)
        _ = try gateway.call("Selector", arguments: ["name": "根"])
        _ = try gateway.call("UseSkillIfReadyThenDoActionsByCount",
                             arguments: ["avatarName": "钟离", "hold": true, "times": 2])
        _ = try gateway.call("Attack", arguments: ["avatarName": "钟离"])
        _ = try gateway.call("End", arguments: [:])
        _ = try gateway.call("SetManualSkillCd", arguments: ["avatarName": "钟离", "seconds": 12.0])
        _ = try gateway.call("BuildTree", arguments: [:])
        var fallback = AutoComboGatewayTree(party: ["钟离"], fallback: true)
        precondition((try? fallback.call("UseBurst", arguments: ["avatarName": "钟离"])) == nil)
        _ = try fallback.call("Charge", arguments: ["avatarName": "钟离"])
        _ = try fallback.call("BuildTree", arguments: [:])
        guard let mainTree = gateway.root, let fallbackTree = fallback.root else {
            throw MapRouteError("发鱼站工具调用没有构建行为树。")
        }
        let gatewayData = try JSONSerialization.data(withJSONObject: [
            "main": mainTree, "fallback": fallbackTree, "manualCooldowns": gateway.cooldowns
        ])
        let gatewayPlan = try AutoComboPlan(data: gatewayData, party: ["钟离"])
        precondition(gatewayPlan.manualCooldowns == ["钟离": 12] && gatewayPlan.text.contains("长按战技"))
    }

    private static func checkCombatFiles() throws {
        let recording = try JSONDecoder().decode(CombatRecording.self, from: Data("""
            {
              "info": {"x":200,"y":100,"width":1920,"height":1200,"recordDpi":1.5},
              "macroEvents":[
                {"type":0,"keyCode":87,"time":0},
                {"type":4,"mouseX":1160,"mouseY":700,"mouseButton":"Right","time":10.25},
                {"type":3,"mouseX":60,"mouseY":-30,"time":20,"cameraOrientation":-7},
                {"type":5,"mouseX":1160,"mouseY":700,"mouseButton":"Right","time":30}
              ]
            }
            """.utf8))
        let actions = try recording.commands().map(\.action)
        precondition(actions == [
            .atTime(.zero), .down(CombatInput(named: "w")!),
            .atTime(.microseconds(10_250)), .cursor(x: 0.5, y: 0.5), .down(.mouse(1)),
            .atTime(.milliseconds(20)), .recordedMovement(x: 40, y: -20, heading: -7),
            .atTime(.milliseconds(30)), .cursor(x: 0.5, y: 0.5), .up(.mouse(1))
        ])
        let conditional = try ConditionalCombatStrategy(data: Data("""
            {
              "Info": {"Name":"测试策略","PreActions":["当前角色 wait(0.2)"]},
              "Actions":[
                {"Index":8,"Name":"后手优先","Action":"attack","EnsureCast":true,
                 "MorePriorities":[{"Priority":2,"Expression":"since() > 5"}]},
                {"Index":4,"Name":"先手优先","Action":"q","Condition":{"Expression":"q-ready()"}}
              ]
            }
            """.utf8), fallbackTitle: "fallback")
        precondition(conditional.title == "测试策略" && conditional.actions[0].ensureCast
                     && conditional.choices.map(\.index) == [8, 4, 8])
        precondition(conditional.preActions[0][0].action == .wait(.milliseconds(200)))
    }

    private static func checkMapMask() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let label = try decoder.decode(MapMaskAPI.Label.self, from: Data(#"{"id":1,"name":"传送点","icon":""}"#.utf8))
        precondition(label.iconURL == nil)
        let payload = Data(#"{"id":5,"label_id":41,"x_pos":-909.75,"y_pos":2302}"#.utf8)
        let point = try decoder.decode(MapMaskAPI.Point.self, from: payload)
        precondition(point.x == 160 && point.y == 20)
        let world = MapScreenBounds(left: 210, right: 10, top: 90, bottom: -10)
        let area = CGRect(x: 20, y: 40, width: 800, height: 500)
        precondition(MapMaskProjection.location(world.project(x: point.x, y: point.y), in: area, circle: false)
                     == CGPoint(x: 220, y: 390))
        precondition(MapMaskProjection.location(world.project(x: 211, y: 20), in: area, circle: false) == nil)

        let result = Data(#"{"center":{"x":160,"y":20},"halfWidth":{"x":0,"y":-100},"area":{"x":0.05,"y":0.02,"width":0.1,"height":0.2}}"#.utf8)
        let mini = try JSONDecoder().decode(MapMaskProjection.MiniViewport.self, from: result)
        typealias Viewport = MapMaskProjection.NativeView
        guard case .big = Viewport.validated(page: "map", map: world, mini: nil, timestamp: 1, now: 200),
              case .mini = Viewport.validated(page: "hud", map: nil, mini: mini, timestamp: 200, now: 200),
              case .hidden = Viewport.validated(page: "hud", map: nil, mini: mini, timestamp: 200, now: 199),
              case .hidden = Viewport.validated(page: "map", map: world, mini: nil, timestamp: 1, now: 201),
              case .hidden = Viewport.validated(page: "map", map: world, mini: mini, timestamp: 1, now: 2),
              case .hidden = Viewport.validated(page: "bag", map: nil, mini: mini, timestamp: 1, now: 2) else {
            throw MapRouteError("原生地图视口页面、时效或互斥检查失败。")
        }
        precondition(mini.project(x: point.x, y: point.y) == CGPoint(x: 0.5, y: 0.5))
        precondition(mini.project(x: 160, y: -30) == CGPoint(x: 0.75, y: 0.5))
        precondition(mini.project(x: 210, y: 20) == CGPoint(x: 0.5, y: 0.75))
        precondition(MapMaskProjection.location(mini.project(x: 260, y: -80), in: area, circle: true) == nil)
        precondition(MapMaskProjection.location(CGPoint(x: 0.99, y: 0.5), in: area, circle: true) != nil)
        precondition(MapMaskProjection.location(CGPoint(x: 0.99, y: 0.6), in: area, circle: true) == nil)
        let rect = mini.area.inContent(CGRect(x: 0.1, y: 0, width: 0.8, height: 1))
        precondition(abs(rect.minX - 0.14) < 0.001 && abs(rect.width - 0.08) < 0.001)
        precondition(rect.minY == 0.02 && rect.height == 0.2)
        // 用实机截图回放得到的小地图位置校验急冻树洞口标注。
        let crystalViewport = try JSONDecoder().decode(MapMaskProjection.MiniViewport.self, from: Data("""
            {"center":{"x":-1643.617,"y":2075.773},"halfWidth":{"x":-176.819,"y":-0.062},
             "area":{"x":0.032407,"y":0.015741,"width":0.110532,"height":0.176852}}
            """.utf8))
        let crystal = try decoder.decode(MapMaskAPI.Point.self, from: Data(#"{"id":2923,"label_id":63,"x_pos":915.5,"y_pos":250.14383833486409}"#.utf8))
        let correctedCrystal = crystal.correctingKnownPosition()
        let crystalArea = crystalViewport.area.inContent(CGRect(x: 0, y: 0, width: 2880, height: 1800))
        let oldMarker = MapMaskProjection.location(crystalViewport.project(x: crystal.x, y: crystal.y), in: crystalArea, circle: true)
        let newMarker = MapMaskProjection.location(crystalViewport.project(x: correctedCrystal.x, y: correctedCrystal.y), in: crystalArea, circle: true)
        precondition(hypot(oldMarker!.x - crystalArea.midX, oldMarker!.y - crystalArea.midY) > 19)
        precondition(hypot(newMarker!.x - crystalArea.midX, newMarker!.y - crystalArea.midY) < 1)
        for updated in [
            MapMaskAPI.Point(id: 2923, labelId: 63, xPos: 894, yPos: 247),
            MapMaskAPI.Point(id: 2924, labelId: 63, xPos: crystal.xPos, yPos: crystal.yPos),
            MapMaskAPI.Point(id: 2923, labelId: 64, xPos: crystal.xPos, yPos: crystal.yPos)
        ] {
            let unchanged = updated.correctingKnownPosition()
            precondition(unchanged.x == updated.x && unchanged.y == updated.y)
        }
        let catalog = MapTeleportCatalog(data: [
            .init(mapName: "Teyvat", description: "", points: [
                .init(name: "望风角", country: "蒙德", type: "TeleportWaypoint",
                      position: [2832.875, 0, -1627.452], tranPosition: nil),
                .init(name: "并列锚点甲", country: "蒙德", type: "TeleportWaypoint",
                      position: [20, 0, 100], tranPosition: nil),
                .init(name: "并列锚点乙", country: "蒙德", type: "TeleportWaypoint",
                      position: [20, 0, 140], tranPosition: nil)
            ])
        ])
        let webPoints = try decoder.decode([MapMaskAPI.Point].self, from: Data("""
            [
              {"id":10,"label_id":3,"x_pos":889,"y_pos":-483.5},
              {"id":11,"label_id":200,"x_pos":889,"y_pos":-483.5},
              {"id":12,"label_id":3,"x_pos":-869.75,"y_pos":2302}
            ]
            """.utf8))
        let corrected = catalog.waypointCorrections(for: webPoints)
        precondition(corrected.count == 1 && corrected[10]?.name == "望风角")
        print("地图遮罩网页坐标转换、大地图投影、旋转小地图与留边校验通过。")
    }

    private static func checkCapturePadding() throws {
        guard let context = CGContext(data: nil, width: 640, height: 400, bitsPerComponent: 8,
                                      bytesPerRow: 640 * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw MapRouteError("无法创建透明留边测试图。")
        }
        context.clear(CGRect(x: 0, y: 0, width: 640, height: 400))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 20, y: 10, width: 590, height: 350))
        guard let image = context.makeImage() else { throw MapRouteError("无法生成留边测试图。") }
        let content = MapCaptureContent.crop(image)
        precondition(content.image.width == 590 && content.image.height == 350)
        precondition(abs(content.rectangle.minX - 20.0 / 640) < 0.005)
        precondition(abs(content.rectangle.minY - 40.0 / 400) < 0.005)

        context.clear(CGRect(x: 0, y: 0, width: 640, height: 400))
        context.fill(CGRect(x: 24, y: 10, width: 592, height: 370))
        guard let padded = context.makeImage() else { throw MapRouteError("无法生成完整窗口留边测试图。") }
        let mapWindow = MapCaptureContent.cropWindowSurface(padded, reportedContent: nil, windowSize: CGSize(width: 1440, height: 900))
        precondition(mapWindow.image.width == 592 && mapWindow.image.height == 370)
        precondition(MapMaskProjection.windowArea(of: mapWindow.rectangle, capturedContent: mapWindow.rectangle)
                     == MapMaskProjection.fullArea)

        // 用户截图中大地图缩小约 4.7%，并向下偏移约 84 像素。
        let bounds = CGRect(x: 0, y: 0, width: 2880, height: 1800)
        let pixels = CGRect(x: 0, y: 84, width: 2746, height: 1716)
        guard let surface = CGContext(data: nil, width: 2880, height: 1800, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage() else {
            throw MapRouteError("无法创建窗口缓冲区测试图。")
        }
        let window = MapCaptureContent.cropWindowSurface(surface, reportedContent: pixels)
        precondition(window.image.width == 2746 && window.image.height == 1716)
        let area = MapMaskProjection.windowArea(of: window.rectangle, capturedContent: window.rectangle)
        precondition(area == MapMaskProjection.fullArea)
        let full = MapMaskProjection.windowArea(of: MapMaskProjection.fullArea, capturedContent: window.rectangle)
            .applying(CGAffineTransform(scaleX: bounds.width, y: bounds.height))
        let marker = CGPoint(x: 1595.0 / 2880, y: 331.0 / 1800)
        let paddedMarker = CGPoint(x: marker.x * window.rectangle.width,
                                   y: window.rectangle.minY + marker.y * window.rectangle.height)
        let location = MapMaskProjection.location(paddedMarker, in: full, circle: false)
        precondition(location.map { hypot($0.x - 1595, $0.y - 331) < 0.01 } == true)
        let clipped = MapCaptureContent.cropWindowSurface(surface, reportedContent: CGRect(x: 0, y: 0, width: 2746, height: 1800))
        precondition(clipped.image === surface, "只有水平裁剪的可见片段不能作为完整窗口")
        let widescreen = MapCaptureContent.cropWindowSurface(surface,
                                                            reportedContent: CGRect(x: 0, y: 90, width: 2880, height: 1620),
                                                            windowSize: CGSize(width: 1440, height: 810))
        precondition(widescreen.image.width == 2880 && widescreen.image.height == 1620)
        precondition(MapMaskProjection.windowArea(of: widescreen.rectangle, capturedContent: widescreen.rectangle)
                     == MapMaskProjection.fullArea)
    }

    /// 画布更换尺寸、区域选项移动后，按原始文字框点击。不能把底图地名或「传送锚点」当成按钮。
    private static func checkTeleportLabels() async throws {
        let statue = MapTeleportCatalog.Destination(name: "七天神像-水", country: "枫丹", type: "Goddess",
            position: [4232.266, 490.37, 4541.794], tranPosition: [4226.2295, 490.4244, 4545.813])
        let player = MapPlayerPosition(x: 4545.813, y: 4226.2295, heading: 303, confidence: 1)
        precondition(statue.matchesLanding(player, altitude: 490.372))
        precondition(!statue.matchesLanding(player, altitude: nil))
        precondition(!statue.matchesLanding(player, altitude: 480))
        precondition(!statue.matchesLanding(.init(x: statue.x, y: statue.y, heading: 0, confidence: 1), altitude: 490.37))
        for invalid: [Double]? in [nil, [], [1, 2], [0, 0, 0], [1, .nan, 2]] {
            let waypoint = MapTeleportCatalog.Destination(name: "传送锚点", country: "枫丹", type: "TeleportWaypoint",
                position: statue.position, tranPosition: invalid)
            precondition(waypoint.landing == nil)
        }
        let reader = MapTextReader()
        let names = MapTeleportLabels.aliases(for: ["璃月", "枫丹", "纳塔", "提瓦特"])
        precondition(names.contains("楓丹") && names.contains("Fontaine"))
        let attributes: [NSAttributedString.Key: Any] = [
            .init(kCTFontAttributeName as String): CTFontCreateWithName("PingFang SC" as CFString, 36, nil),
            .init(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)
        ]
        for (width, height, xOffset, yOffset) in [(1440, 810, 0.0, 0.0), (1728, 1080, 0.05, 0.08)] {
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
                throw MapRouteError("无法创建地图文字测试图。")
            }
            context.setFillColor(gray: 0.15, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            func draw(_ text: String, x: Double, baseline: Double) {
                context.textPosition = CGPoint(x: x * Double(width), y: (1 - baseline) * Double(height))
                CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes)), context)
            }
            func frame() throws -> CGImage {
                guard let image = context.makeImage() else { throw MapRouteError("无法生成地图文字测试图。") }
                return image
            }
            draw("枫丹", x: 0.43, baseline: 0.46)
            draw("提瓦特", x: 0.87, baseline: 0.96)
            var image = try frame()
            let selector = try await reader.labels(names, in: image, region: MapTeleportLabels.selector, match: .word)
            precondition(selector.count == 1 && selector[0].name == "提瓦特" && selector[0].location.x > 0.87)
            let mapLabels = try await reader.labels(names, in: image, region: MapTeleportLabels.menu)
            precondition(!MapTeleportLabels.hasAreaMenu(mapLabels))

            let fontaineX = 0.74 + xOffset
            let fontaineY = 0.39 + yOffset
            draw("璃月", x: fontaineX, baseline: fontaineY - 0.13)
            draw("枫丹 83%", x: fontaineX, baseline: fontaineY)
            draw("纳塔", x: fontaineX, baseline: fontaineY + 0.13)
            draw("传送锚点", x: 0.70, baseline: 0.90)
            image = try frame()
            let rows = try await reader.labels(names, in: image, region: MapTeleportLabels.menu)
            precondition(MapTeleportLabels.hasAreaMenu(rows))
            let fontaineNames = MapTeleportLabels.aliases(for: ["枫丹"])
            guard let fontaine = MapTeleportLabels.best(rows.filter({ fontaineNames.contains($0.name) })) else {
                throw MapRouteError("地图区域选择未识别出枫丹。")
            }
            precondition(abs(fontaine.location.x - (fontaineX + 36 / Double(width))) < 0.018)
            precondition(abs(fontaine.location.y - (fontaineY - 14 / Double(height))) < 0.018)
            let decoy = try await reader.labels(MapTeleportLabels.teleport, in: image, region: MapTeleportLabels.confirmation, match: .word)
            precondition(decoy.isEmpty)
            draw("传送", x: 0.86, baseline: 0.91)
            image = try frame()
            let buttons = try await reader.labels(MapTeleportLabels.teleport, in: image, region: MapTeleportLabels.confirmation, match: .word)
            precondition(buttons.count == 1 && buttons[0].location.x > 0.86)
        }
        print("地图入口、区域文字框和传送按钮坐标校验通过。")
    }

    private static func checkScript(executable: URL) throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "bgi-script-check-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "test.js")
        try Data("""
            if (!await pathingScript.run({info: {name: "检测"}, positions: [{x: 1, y: 2}]})) {
                throw new Error("没有收到路线成功结果");
            }
            if (await pathingScript.RunFile("nested/测试.json")) throw new Error("应接收到失败结果");
            const position = genshin.GetPositionFromMap("Teyvat");
            if (position.X !== 12 || position.Y !== 23) throw new Error("脚本读到错误的地图坐标");
            const fight = new AutoFightParam("strategy.json");
            fight.Timeout = 7;
            await dispatcher.RunAutoFightTask(fight);
            await dispatcher.runCombatScript("e,wait(0.2)", "钟离");
            await dispatcher.RunTask(new SoloTask("AutoFight"));
            const strategies = strategyFile.ReadPathSync("队伍");
            if (strategies.length !== 1 || strategies[0] !== "队伍/策略.txt") throw new Error("策略目录结果错误");
            """.utf8).write(to: url)
        let worker = Process()
        let requests = Pipe()
        let replies = Pipe()
        worker.executableURL = executable
        worker.arguments = [url.path]
        worker.standardOutput = requests
        worker.standardInput = replies
        try worker.run()
        try requests.fileHandleForWriting.close()
        try replies.fileHandleForReading.close()
        defer {
            try? requests.fileHandleForReading.close()
            try? replies.fileHandleForWriting.close()
            if worker.isRunning { worker.terminate() }
        }
        for (index, expected) in ["run", "runFile", "game.position", "game.autoFight",
                                  "game.combatScript", "game.autoFight", "strategyList", "done"].enumerated() {
            let line = try readLine(from: requests.fileHandleForReading)
            let request = try JSONDecoder().decode([String: String].self, from: line)
            precondition(request["command"] == expected, "脚本请求顺序或方法名错误。")
            switch expected {
            case "run":
                let route = try MapRoute(data: Data((request["argument"] ?? "").utf8))
                precondition(route.points.first?.x == 1)
                try replies.fileHandleForWriting.write(contentsOf: Data("{\"ok\":true,\"value\":\"true\"}\n".utf8))
            case "runFile":
                precondition(request["argument"] == "nested/测试.json")
                try replies.fileHandleForWriting.write(contentsOf: Data("{\"ok\":true,\"value\":\"false\"}\n".utf8))
            case "game.position":
                let args = try JSONDecoder().decode([String: String].self, from: Data((request["argument"] ?? "").utf8))
                precondition(args["scene"] == "Teyvat")
                let data = try JSONSerialization.data(withJSONObject: ["ok": true, "value": #"{"X":12,"Y":23}"#])
                try replies.fileHandleForWriting.write(contentsOf: data + Data([10]))
            case "game.autoFight", "game.combatScript":
                let argument = Data((request["argument"] ?? "").utf8)
                let object = try JSONSerialization.jsonObject(with: argument) as? [String: Any]
                if index == 3 {
                    let param = object?["fight"] as? [String: Any]
                    precondition(param?["CombatStrategyPath"] as? String == "strategy.json" && param?["Timeout"] as? Int == 7)
                } else if expected == "game.combatScript" {
                    precondition(object?["script"] as? String == "e,wait(0.2)" && object?["avatarName"] as? String == "钟离")
                }
                try replies.fileHandleForWriting.write(contentsOf: Data("{\"ok\":true}\n".utf8))
            case "strategyList":
                precondition(request["argument"] == "队伍")
                let data = try JSONSerialization.data(withJSONObject: ["ok": true, "value": #"["队伍/策略.txt"]"#])
                try replies.fileHandleForWriting.write(contentsOf: data + Data([10]))
            default: break
            }
        }
        worker.waitUntilExit()
        precondition(worker.terminationStatus == 0)
    }

    private static func readLine(from handle: FileHandle) throws -> Data {
        // 夹具只产生短消息，逐字节读取保持每条消息独立。
        var data = Data()
        while data.count < 4096, let byte = try handle.read(upToCount: 1), !byte.isEmpty {
            if byte.first == 10 { return data }
            data.append(byte)
        }
        throw MapRouteError("脚本运行器未返回完整测试消息。")
    }
}
