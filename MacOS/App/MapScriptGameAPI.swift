import Foundation
import CoreGraphics

/// 提供路线脚本直接依赖的原版 genshin 地图、传送和队伍接口。
@MainActor
final class MapScriptGameAPI {
    private struct Arguments: Decodable {
        var scene: String?
        var method: String?
        var x: Double?
        var y: Double?
        var force: Bool?
        var name: String?
        var hour: Int?
        var minute: Int?
        var fight: MapScriptCombatParameters?
        var script: String?
        var avatarName: String?
    }

    private let game: MapGameSession
    private let controlScheme: GameControlScheme
    private var worker: MapRecognitionWorker?
    private var settings: (MapRouteScene, String)?
    private let fightReference: String
    private let fightOptions: AutoFightTask.Options
    private let combo: AutoComboPlan?
    private let status: (String) -> Void
    private let nativePick: FaritoneCombat.Pick?
    private let pick: (CGImage) async throws -> Bool

    init(game: MapGameSession, controlScheme: GameControlScheme, fightReference: String, fightOptions: AutoFightTask.Options, combo: AutoComboPlan?,
         nativePick: FaritoneCombat.Pick? = nil, status: @escaping (String) -> Void, pick: @escaping (CGImage) async throws -> Bool) {
        self.game = game
        self.controlScheme = controlScheme
        self.fightReference = fightReference
        self.fightOptions = fightOptions
        self.combo = combo
        self.status = status
        self.nativePick = nativePick
        self.pick = pick
    }

    func close() async {
        await worker?.close()
        worker = nil
        settings = nil
    }

    func execute(_ command: String, json: String) async throws -> String? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .custom { keys in
            let key = keys.last?.stringValue ?? ""
            let normalized = key.first.map { $0.lowercased() + key.dropFirst() } ?? ""
            return MapScriptCombatParameters.Key(stringValue: normalized)
        }
        let arguments = try decoder.decode(Arguments.self, from: Data(json.utf8))
        guard let scene = MapRouteScene(rawValue: arguments.scene ?? "Teyvat") else {
            throw MapRouteError("无效的脚本地图名称。")
        }
        let method = arguments.method ?? "TemplateMatch"
        guard ["TemplateMatch", "SIFT"].contains(method) else { throw MapRouteError("无效的脚本地图匹配方法。") }
        if controlScheme == .faritone, command == "game.bigMap" {
            guard scene == .teyvat else { return "null" }
            let client = FaritoneRouteTelemetry()
            let view = try await client.mapView(expectedPID: game.processIdentifier)
            await client.close()
            try Task.checkCancellation()
            guard case .big(let bounds) = view else { return "null" }
            return try coordinates(((bounds.left + bounds.right) / 2, (bounds.top + bounds.bottom) / 2))
        }
        if controlScheme == .faritone, command == "game.position" || command == "game.heading" {
            let position = try await FaritoneRouteTelemetry().readPosition(expectedPID: game.processIdentifier, scene: scene)
            return command == "game.heading" ? String(position.heading) : try coordinates((position.x, position.y))
        }
        // 其它原版命令会先打开菜单再识图，必须在任何输入之前拒绝。
        if controlScheme == .faritone, !["game.tp", "game.autoFight", "game.combatScript"].contains(command) {
            throw MapRouteError("Faritone 暂不支持无识图脚本命令「\(command)」。")
        }
        let worker = await recognizer(scene, method: method)
        switch command {
        case "game.autoFight":
            let reference = arguments.fight?.reference ?? fightReference
            if arguments.fight?.reference != nil && (reference.hasPrefix("/") || reference.contains(":\\")
                || reference.contains(":/") && !reference.hasPrefix("auto:") && !reference.hasPrefix("keymouse:")) {
                throw MapRouteError("脚本传入的战斗策略必须引用本机策略库。")
            }
            let options = arguments.fight?.applying(to: fightOptions) ?? fightOptions
            let task = AutoFightTask(game: game, worker: worker, status: status, nativePick: nativePick, pick: pick)
            do {
                try await task.run(CombatStrategyLibrary.candidates(for: reference, combo: combo),
                                   autoMatch: CombatStrategyLibrary.isAutomatic(reference), options: options)
            } catch {
                try await task.recoverWithoutWaypoint(from: error, scene: scene)
                throw MapRouteError("已前往七天神像恢复，请从战斗前重新运行。")
            }
            return nil
        case "game.combatScript":
            guard let script = arguments.script else { throw MapRouteError("策略字符串不能为空。") }
            let target = try MapCombatCommands.parseTarget(arguments.avatarName ?? "")
            let task = AutoFightTask(game: game, worker: worker, status: status)
            try await task.runOnce(MapCombatCommands.parse(script, defaultTarget: target), teamOverride: fightOptions.teamOverride)
            return nil
        case "game.tp":
            guard let x = arguments.x, let y = arguments.y, x.isFinite, y.isFinite else {
                throw MapRouteError("传送必须提供有效的 X 和 Y 坐标。")
            }
            var point = MapRoutePoint(x: x, y: y, type: "teleport")
            if arguments.force == true { point.action = "force_tp" }
            let client = controlScheme == .faritone ? FaritoneRouteTelemetry() : nil
            if let client {
                guard scene == .teyvat else { throw MapRouteError("Faritone 当前仅支持提瓦特地图。") }
                try await client.start(expectedPID: game.processIdentifier)
            }
            do {
                _ = try await MapRouteTeleporter(game: game, worker: worker, scene: scene, telemetry: client).teleport(to: point)
            } catch {
                await client?.close()
                throw error
            }
            await client?.close()
            return nil
        case "game.position":
            let image = try await game.capture()
            let position = try await worker.recognize(MapPlayerPosition?.self, command: .locate, image: image)
            return try coordinates(position.map { ($0.x, $0.y) })
        case "game.bigMap":
            let image = try await game.capture()
            let bounds = try await worker.recognize(MapScreenBounds?.self, command: .mapBounds, image: image)
            return try coordinates(bounds.map { (($0.left + $0.right) / 2, ($0.top + $0.bottom) / 2) })
        case "game.heading":
            let image = try await game.capture()
            let value = try await worker.recognize(Double?.self, command: .heading, image: image)
            return value.map { String($0) } ?? "null"
        case "game.switchParty":
            guard let name = arguments.name, !name.isEmpty else { return "false" }
            do {
                try await MapGameActions(game: game, worker: worker).switchParty(named: name)
                return "true"
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                return "false"
            }
        case "game.setTime":
            guard let hour = arguments.hour, let minute = arguments.minute, (0...24).contains(hour),
                  (0...59).contains(minute) else { throw MapRouteError("脚本的游戏时间超出了范围。") }
            try await MapGameActions(game: game, worker: worker).setTime("\(hour):\(minute)")
            return nil
        default:
            throw MapRouteError("无效的 genshin 地图接口。")
        }
    }

    private func recognizer(_ scene: MapRouteScene, method: String) async -> MapRecognitionWorker {
        if let worker, settings?.0 == scene, settings?.1 == method { return worker }
        await close()
        let next = MapRecognitionWorker(scene: scene, method: method, scheme: controlScheme)
        worker = next
        settings = (scene, method)
        return next
    }

    private func coordinates(_ values: (Double, Double)?) throws -> String {
        guard let (x, y) = values else { return "null" }
        let data = try JSONEncoder().encode(["X": x, "Y": y, "x": x, "y": y])
        return String(decoding: data, as: UTF8.self)
    }
}
