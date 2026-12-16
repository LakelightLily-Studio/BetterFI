import Foundation
import JavaScriptCore

/// JavaScriptCore 在独立进程运行。每次宿主调用等待主程序返回，停止任务时可以终止进程。
@main
struct MapScriptWorker {
    private struct Request: Codable {
        let command: String
        let argument: String
    }

    private struct Reply: Decodable {
        let ok: Bool
        let value: String?
        let error: String?
    }

    static func main() throws {
        guard CommandLine.arguments.count == 2, let context = JSContext() else {
            throw WorkerError("无法初始化 JavaScript 运行环境。")
        }
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        let source = try String(contentsOf: url, encoding: .utf8)
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        var finished = false
        var failure: String?
        let call: @convention(block) (String, String) -> String = { command, argument in
            do {
                let request = try encoder.encode(Request(command: command, argument: argument))
                try FileHandle.standardOutput.write(contentsOf: request + Data([10]))
                guard let line = readLine(), !line.isEmpty else { throw WorkerError("路线宿主已关闭。") }
                _ = try decoder.decode(Reply.self, from: Data(line.utf8))
                return line
            } catch {
                let description = error.localizedDescription
                let bytes = try? JSONSerialization.data(withJSONObject: ["ok": false, "error": description])
                return bytes.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            }
        }
        let done: @convention(block) (String) -> Void = { message in
            failure = message.isEmpty ? nil : message
            finished = true
        }
        context.setObject(call, forKeyedSubscript: "__mapCall" as NSString)
        context.setObject(done, forKeyedSubscript: "__mapDone" as NSString)
        context.exceptionHandler = { _, exception in
            failure = exception?.toString() ?? "JavaScript 执行失败。"
            finished = true
        }
        context.evaluateScript("""
            const invoke = (command, argument = "") => {
                const reply = JSON.parse(__mapCall(command, String(argument)));
                if (!reply.ok) throw new Error(reply.error);
                return reply.value;
            };
            const route = {
                run: async json => invoke("run", typeof json === "string" ? json : JSON.stringify(json)) === "true",
                runFile: async path => invoke("runFile", path) === "true",
                runFileFromUser: async path => invoke("runFileFromUser", path) === "true",
                isExists: path => invoke("exists", path) === "true",
                isFile: path => invoke("isFile", path) === "true",
                isFolder: path => invoke("isFolder", path) === "true",
                readPathSync: (path = "./") => JSON.parse(invoke("list", path)),
                readTextSync: path => invoke("readUser", path)
            };
            for (const key of Object.keys(route)) route[key[0].toUpperCase() + key.slice(1)] = route[key];
            globalThis.pathingScript = Object.freeze(route);
            const mapCall = (command, args = {}) => {
                const reply = invoke("game." + command, JSON.stringify(args));
                return reply === undefined || reply === null ? null : JSON.parse(reply);
            };
            const game = {
                tp: async (x, y, map = "Teyvat", force = false) =>
                    mapCall("tp", { x: Number(x), y: Number(y), scene: typeof map === "boolean" ? "Teyvat" : map,
                        force: typeof map === "boolean" ? map : force }),
                getPositionFromMap: (scene = "Teyvat") => mapCall("position", { scene }),
                getPositionFromMapWithMatchingMethod: (first, second) =>
                    mapCall("position", second === undefined ? { method: first } : { scene: first, method: second }),
                getPositionFromBigMap: (scene = "Teyvat") => mapCall("bigMap", { scene }),
                getCameraOrientation: () => mapCall("heading"),
                switchParty: async name => mapCall("switchParty", { name }),
                setTime: async (hour, minute) => mapCall("setTime", { hour: Number(hour), minute: Number(minute) })
            };
            for (const key of Object.keys(game)) game[key[0].toUpperCase() + key.slice(1)] = game[key];
            globalThis.genshin = Object.freeze(game);
            globalThis.AutoFightParam = class AutoFightParam {
                constructor(strategyName) {
                    if (strategyName) this.CombatStrategyPath = String(strategyName);
                }
                setCombatStrategyPath(strategyName) { this.CombatStrategyPath = String(strategyName || ""); }
                SetCombatStrategyPath(strategyName) { this.setCombatStrategyPath(strategyName); }
            };
            globalThis.SoloTask = class SoloTask {
                constructor(name, config = {}) { this.Name = name; this.Config = config; }
            };
            const dispatch = {
                runAutoFightTask: async param => mapCall("autoFight", { fight: param || {} }),
                runCombatScript: async (script, avatarName = null) => mapCall("combatScript", { script, avatarName }),
                runTask: async task => {
                    const name = typeof task === "string" ? task : task?.Name ?? task?.name;
                    if (name !== "AutoFight") throw new Error("此独立任务尚未接入 macOS：" + name);
                    return mapCall("autoFight", { fight: task?.Config ?? task?.config ?? {} });
                }
            };
            for (const key of Object.keys(dispatch)) dispatch[key[0].toUpperCase() + key.slice(1)] = dispatch[key];
            globalThis.dispatcher = Object.freeze(dispatch);
            const strategyFiles = {
                isExists: path => invoke("strategyExists", path) === "true",
                isFile: path => invoke("strategyFile", path) === "true",
                isFolder: path => invoke("strategyFolder", path) === "true",
                readPathSync: (path = "./") => JSON.parse(invoke("strategyList", path))
            };
            for (const key of Object.keys(strategyFiles)) strategyFiles[key[0].toUpperCase() + key.slice(1)] = strategyFiles[key];
            globalThis.strategyFile = Object.freeze(strategyFiles);
            globalThis.file = Object.freeze({
                readTextSync: path => invoke("read", path),
                readText: async path => invoke("read", path),
                ReadText: async path => invoke("read", path)
            });
            const log = (format, ...values) => invoke("log", [format, ...values].join(" "));
            globalThis.log = Object.freeze({ info: log, warn: log, error: log, debug: log });
            globalThis.console = Object.freeze({ log, warn: log, error: log });
            globalThis.sleep = async ms => { invoke("sleep", ms); };
            globalThis.settings = {};
            """)
        context.evaluateScript("""
            (async () => {
            \(source)
            })().then(() => __mapDone(""), error => __mapDone(String(error)));
            """, withSourceURL: url)
        while !finished {
            _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
            Thread.sleep(forTimeInterval: 0.01)
        }
        let request = try encoder.encode(Request(command: failure == nil ? "done" : "error", argument: failure ?? ""))
        try FileHandle.standardOutput.write(contentsOf: request + Data([10]))
    }

    private struct WorkerError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}
